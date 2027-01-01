import CryptoKit
import Foundation
import llama
import os

public enum LlamaError: LocalizedError, Sendable {
    case modelChanged
    case loadFailed
    case contextFailed
    case tokenizationFailed
    case decodeFailed(Int32)
    case invalidGrammar
    case grammarOutputIncomplete

    public var errorDescription: String? {
        switch self {
        case .modelChanged: "The local model changed before it could be loaded."
        case .loadFailed: "Couldn't load the local GGUF model on this device."
        case .contextFailed: "Couldn't allocate inference context for the local model."
        case .tokenizationFailed: "Couldn't encode prompt tokens."
        case .decodeFailed(let code): "Local inference failed (code \(code))."
        case .invalidGrammar: "Couldn't initialize the local model's generation grammar."
        case .grammarOutputIncomplete: "The local model reached its token limit before finishing the constrained response."
        }
    }
}

private final class LlamaCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

/// A queued inference keeps the weights alive even if the cache is cleared.
private final class LoadedLlamaModel: @unchecked Sendable {
    let raw: OpaquePointer
    /// Ask's plan adapter, loaded only for the model it was trained on.
    let planAdapter: OpaquePointer?

    init(raw: OpaquePointer, planAdapter: OpaquePointer? = nil) {
        self.raw = raw
        self.planAdapter = planAdapter
    }

    deinit {
        if let planAdapter { llama_adapter_lora_free(planAdapter) }
        llama_model_free(raw)
    }
}

/// A llama context between questions, holding `standing` and nothing else.
private final class LlamaContext: @unchecked Sendable {
    let raw: OpaquePointer
    let model: LoadedLlamaModel
    var standing: [llama_token] = []

    init(raw: OpaquePointer, model: LoadedLlamaModel) {
        self.raw = raw
        self.model = model
    }

    /// Removes everything from `count` on.
    func cut(to count: Int) -> Bool {
        llama_memory_seq_rm(llama_get_memory(raw), 0, llama_pos(count), -1)
    }

    deinit { llama_free(raw) }
}

/// The LoRA adapter bundled for planning with the pinned Qwen 2.5 1.5B. It's checked against its pinned hash
/// before use, and skipped (plain model) if it's missing or changed.
enum PlanAdapter {
    static let sha256 = "e1faa79d0a458de4bc39d5fa5a4a4c3918387f0cc4e5949f550fadcb9ebc4c69"

    static func applies(to file: VerifiedGGUF) -> Bool {
        file.url.lastPathComponent == LocalOpenModel.qwen1_5B.filename
    }

    static var verifiedURL: URL? {
        guard let url = Bundle.module.url(forResource: "ask-plan-1.5b-lora", withExtension: "gguf"),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return digest == sha256 ? url : nil
    }
}

/// Manages `llama.cpp` model weights and runs C inference on a dedicated serial queue so cooperative
/// concurrency never stalls and Stop cancels token generation right away.
public actor LlamaRunner {
    private static let timing = OSSignposter(subsystem: "app.totality", category: "Playback")
    #if DEBUG
    /// Times and sizes for a real phone, never a word of anyone's.
    private static let log = Logger(subsystem: "app.totality", category: "AskTiming")
    #endif
    private static let backendInitOnce: Void = {
        llama_backend_init()
    }()

    private let loader = LoadOnce<VerifiedGGUF, LoadedLlamaModel>()
    /// Counts unloads, so getting ready that began before one loads nothing after it.
    private(set) var unloads = 0
    private nonisolated let contexts = KeptContexts<LlamaContext>()
    private nonisolated let queue = DispatchQueue(label: "app.totality.ai.llama", qos: .userInitiated)

    public init() {}

    /// Drops the kept contexts: sign-out, unload and any change of access, also in the middle of an answer.
    public nonisolated func forget() {
        contexts.invalidate()
        queue.async { [contexts] in contexts.removeAll() }
    }

    public func unload() async {
        unloads += 1
        forget()
        await loader.drop()
    }

    /// Loads the weights ahead of the first question, when the phone has room for them.
    func prepare(_ file: VerifiedGGUF, since: Int) async {
        let bytes = (try? file.url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard since == unloads, AskPhone.current().mayLoadEarly(modelBytes: bytes) else { return }
        _ = Self.backendInitOnce
        _ = try? await ensureModel(for: file)
    }

    func generate(
        file: VerifiedGGUF,
        systemPrompt: String,
        userPrompt: String,
        maxTokens: Int = 384,
        preservePlayback: Bool = false,
        grammar: String? = nil,
        usePlanAdapter: Bool = false
    ) async throws -> String {
        _ = Self.backendInitOnce
        let loadedModel = try await ensureModel(for: file)
        try Task.checkCancellation()
        let cancelFlag = LlamaCancellation()
        // A plan is read only once it's whole.
        let onText = grammar == nil ? AskStream.raw : nil

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [contexts] in
                    do {
                        let output = try withExtendedLifetime(loadedModel) {
                            try Self.runInference(
                                loaded: loadedModel,
                                contexts: contexts,
                                adapter: usePlanAdapter ? loadedModel.planAdapter : nil,
                                usePlanAdapter: usePlanAdapter,
                                systemPrompt: systemPrompt,
                                userPrompt: userPrompt,
                                maxTokens: maxTokens,
                                preservePlayback: preservePlayback,
                                grammar: grammar,
                                onText: onText,
                                cancellation: cancelFlag
                            )
                        }
                        continuation.resume(returning: output)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            cancelFlag.cancel()
        }
    }

    private func ensureModel(for file: VerifiedGGUF) async throws -> LoadedLlamaModel {
        guard GGUFFileIdentity(at: file.url) == file.identity else { throw LlamaError.modelChanged }
        return try await loader.value(for: file) { [queue, contexts] in
            // Contexts kept for other weights would hold them in memory.
            contexts.invalidate()
            queue.async { contexts.removeAll() }
            return try await Self.load(file, on: queue)
        }
    }

    private static func load(_ file: VerifiedGGUF, on queue: DispatchQueue) async throws -> LoadedLlamaModel {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<LoadedLlamaModel, Error>) in
            queue.async {
                var params = llama_model_default_params()
                #if targetEnvironment(simulator)
                params.n_gpu_layers = 0
                #else
                params.n_gpu_layers = 99
                #endif
                do {
                    let model = try file.withFile { handle in
                        guard let ptr = llama_model_load_from_file_ptr(handle, params) else { throw LlamaError.loadFailed }
                        let adapter = PlanAdapter.applies(to: file)
                            ? PlanAdapter.verifiedURL.flatMap { llama_adapter_lora_init(ptr, $0.path) }
                            : nil
                        return LoadedLlamaModel(raw: ptr, planAdapter: adapter)
                    }
                    continuation.resume(returning: model)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func runInference(
        loaded: LoadedLlamaModel,
        contexts: KeptContexts<LlamaContext>,
        adapter: OpaquePointer?,
        usePlanAdapter: Bool,
        systemPrompt: String,
        userPrompt: String,
        maxTokens: Int,
        preservePlayback: Bool,
        grammar: String?,
        onText: (@Sendable (String) -> Void)?,
        cancellation: LlamaCancellation
    ) throws -> String {
        if cancellation.isCancelled { throw CancellationError() }
        let interval = timing.beginInterval("Ask inference")
        defer { timing.endInterval("Ask inference", interval) }

        let model = loaded.raw
        var ctxParams = llama_context_default_params()
        let batchCapacity = 512
        ctxParams.n_ctx = 4096
        ctxParams.n_batch = UInt32(batchCapacity)
        let threadLimit = preservePlayback ? 2 : 6
        let threads = Int32(max(1, min(threadLimit, ProcessInfo.processInfo.processorCount - 1)))
        ctxParams.n_threads = threads
        ctxParams.n_threads_batch = threads

        guard let vocab = llama_model_get_vocab(model) else {
            throw LlamaError.loadFailed
        }
        let sampler = try makeSampler(vocab: vocab, grammar: grammar)
        defer { llama_sampler_free(sampler) }

        let formatted = formatPrompt(model: model, systemPrompt: systemPrompt, userPrompt: userPrompt)
        var promptTokens = try tokenize(formatted, vocab: vocab, addSpecial: true, parseSpecial: true)
        let envelope = (try? tokenize(
            formatPrompt(model: model, systemPrompt: systemPrompt, userPrompt: ""),
            vocab: vocab, addSpecial: true, parseSpecial: true
        )) ?? []
        let maxPromptTokens = Int(ctxParams.n_ctx) - maxTokens - 32
        if promptTokens.count > maxPromptTokens, maxPromptTokens > 64 {
            promptTokens = Self.fitPromptTokens(full: promptTokens, envelope: envelope, maxCount: maxPromptTokens)
        }

        let epoch = contexts.epoch
        let limit = AskPhone.current().contextsToKeep
        let plan = usePlanAdapter
        var taken = contexts.take(plan: plan)
        if limit == 0 || taken?.model !== loaded { taken = nil }
        contexts.trim(to: limit - 1)
        let context: LlamaContext
        if let taken {
            context = taken
            llama_set_n_threads(context.raw, threads, threads)
        } else {
            guard let ctx = llama_init_from_model(model, ctxParams) else { throw LlamaError.contextFailed }
            context = LlamaContext(raw: ctx, model: loaded)
            if let adapter {
                var adapters: [OpaquePointer?] = [adapter]
                var scales: [Float] = [1]
                guard llama_set_adapters_lora(ctx, &adapters, 1, &scales) == 0 else { throw LlamaError.contextFailed }
            }
        }
        let ctx = context.raw
        let standing = limit > 0 ? AskPromptFeed.standing(prompt: promptTokens, envelope: envelope) : []
        var holdsStanding = !standing.isEmpty && context.standing.starts(with: standing)
        // Whatever happens, this question's words are cut out before the context is kept.
        defer {
            if holdsStanding, context.cut(to: standing.count) {
                context.standing = standing
                contexts.put(context, plan: plan, since: epoch, limit: limit)
            }
        }

        let decode = { (tokens: [llama_token]) throws in
            var cursor = 0
            while cursor < tokens.count {
                if cancellation.isCancelled { throw CancellationError() }
                let end = min(cursor + batchCapacity, tokens.count)
                var slice = Array(tokens[cursor..<end])
                let status = slice.withUnsafeMutableBufferPointer { buf -> Int32 in
                    let batch = llama_batch_get_one(buf.baseAddress, Int32(buf.count))
                    return llama_decode(ctx, batch)
                }
                guard status == 0 else {
                    throw LlamaError.decodeFailed(status)
                }
                cursor = end
            }
        }
        #if DEBUG
        let started = ContinuousClock.now
        var toldFirstWord = false
        #endif
        let reused = try AskPromptFeed.feed(prompt: promptTokens, standing: standing, kept: context.standing,
                                            cut: context.cut(to:)) { tokens in
            try decode(tokens)
            holdsStanding = !standing.isEmpty
        }
        guard reused != nil else { throw LlamaError.contextFailed }

        var outputBytes: [UInt8] = []
        let stopMarkers = ["<|im_end|>", "<|eot_id|>", "</s>"]

        for _ in 0..<maxTokens {
            if cancellation.isCancelled { throw CancellationError() }
            var token = llama_sampler_sample(sampler, ctx, -1)
            if llama_vocab_is_eog(vocab, token) {
                if grammar != nil { return String(decoding: outputBytes, as: UTF8.self) }
                break
            }

            #if DEBUG
            if !toldFirstWord {
                toldFirstWord = true
                let milliseconds = (ContinuousClock.now - started) / .milliseconds(1)
                let free = AskPhone.current().freeBytes ?? -1
                Self.log.debug("first word \(milliseconds, format: .fixed(precision: 0)) ms, prompt \(promptTokens.count), reused \(reused ?? 0), free \(free)")
            }
            #endif

            let piece = tokenPieceBytes(token, vocab: vocab)
            outputBytes.append(contentsOf: piece)

            if grammar == nil, let text = String(bytes: outputBytes, encoding: .utf8),
               stopMarkers.contains(where: { text.hasSuffix($0) }) {
                break
            }
            // Half a letter waits for its other half.
            if let onText, let text = String(bytes: outputBytes, encoding: .utf8) { onText(text) }

            let status = withUnsafeMutablePointer(to: &token) { ptr in
                let batch = llama_batch_get_one(ptr, 1)
                return llama_decode(ctx, batch)
            }
            if status != 0 {
                if grammar != nil { throw LlamaError.decodeFailed(status) }
                break
            }
        }

        if grammar != nil { throw LlamaError.grammarOutputIncomplete }
        var raw = String(decoding: outputBytes, as: UTF8.self)
        for marker in stopMarkers {
            if let range = raw.range(of: marker) {
                raw = String(raw[..<range.lowerBound])
            }
        }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func makeSampler(vocab: OpaquePointer?, grammar: String?) throws -> UnsafeMutablePointer<llama_sampler> {
        let params = llama_sampler_chain_default_params()
        guard let sampler = llama_sampler_chain_init(params) else {
            throw LlamaError.contextFailed
        }
        llama_sampler_chain_add(sampler, llama_sampler_init_penalties(64, 1.08, 0.0, 0.0))
        if let grammar {
            guard let constraint = llama_sampler_init_grammar(vocab, grammar, "root") else {
                llama_sampler_free(sampler)
                throw LlamaError.invalidGrammar
            }
            // Filter before top-k and top-p so they rank only tokens that the grammar allows.
            llama_sampler_chain_add(sampler, constraint)
        }
        llama_sampler_chain_add(sampler, llama_sampler_init_top_k(40))
        llama_sampler_chain_add(sampler, llama_sampler_init_top_p(0.9, 1))
        llama_sampler_chain_add(sampler, llama_sampler_init_temp(0.35))
        llama_sampler_chain_add(sampler, llama_sampler_init_dist(42))
        return sampler
    }

    private static func formatPrompt(model: OpaquePointer, systemPrompt: String, userPrompt: String) -> String {
        if let templatePtr = llama_model_chat_template(model, nil) {
            let sysRole = strdup("system")
            let sysContent = strdup(systemPrompt)
            let usrRole = strdup("user")
            let usrContent = strdup(userPrompt)
            defer {
                free(sysRole)
                free(sysContent)
                free(usrRole)
                free(usrContent)
            }
            var messages = [
                llama_chat_message(role: sysRole, content: sysContent),
                llama_chat_message(role: usrRole, content: usrContent),
            ]
            let approx = max(1024, (systemPrompt.utf8.count + userPrompt.utf8.count) * 2)
            var buffer = [CChar](repeating: 0, count: approx)
            let written = messages.withUnsafeMutableBufferPointer { msgPtr in
                llama_chat_apply_template(templatePtr, msgPtr.baseAddress, msgPtr.count, true, &buffer, Int32(buffer.count))
            }
            if written > 0 {
                if Int(written) >= buffer.count {
                    buffer = [CChar](repeating: 0, count: Int(written) + 8)
                    let retry = messages.withUnsafeMutableBufferPointer { msgPtr in
                        llama_chat_apply_template(templatePtr, msgPtr.baseAddress, msgPtr.count, true, &buffer, Int32(buffer.count))
                    }
                    if retry > 0, retry < buffer.count {
                        let utf8 = buffer.prefix(Int(retry)).map { UInt8(bitPattern: $0) }
                        return String(decoding: utf8, as: UTF8.self)
                    }
                } else {
                    let utf8 = buffer.prefix(Int(written)).map { UInt8(bitPattern: $0) }
                    return String(decoding: utf8, as: UTF8.self)
                }
            }
        }
        return "<|im_start|>system\n\(systemPrompt)\n<|im_end|>\n<|im_start|>user\n\(userPrompt)\n<|im_end|>\n<|im_start|>assistant\n"
    }

    private static func tokenize(
        _ text: String,
        vocab: OpaquePointer,
        addSpecial: Bool,
        parseSpecial: Bool
    ) throws -> [llama_token] {
        let utf8 = Array(text.utf8CString)
        let textLen = Int32(max(0, utf8.count - 1))
        let countGuess = utf8.withUnsafeBufferPointer { ptr in
            llama_tokenize(vocab, ptr.baseAddress, textLen, nil, 0, addSpecial, parseSpecial)
        }
        let needed = countGuess < 0 ? Int(-countGuess) : Int(countGuess)
        guard needed > 0 else { throw LlamaError.tokenizationFailed }

        var tokens = [llama_token](repeating: 0, count: needed)
        let actual = utf8.withUnsafeBufferPointer { textPtr in
            tokens.withUnsafeMutableBufferPointer { tokPtr in
                llama_tokenize(vocab, textPtr.baseAddress, textLen, tokPtr.baseAddress, Int32(needed), addSpecial, parseSpecial)
            }
        }
        guard actual >= 0 else { throw LlamaError.tokenizationFailed }
        return Array(tokens.prefix(Int(actual)))
    }

    private static func tokenPieceBytes(_ token: llama_token, vocab: OpaquePointer) -> [UInt8] {
        var buf = [CChar](repeating: 0, count: 128)
        var length = llama_token_to_piece(vocab, token, &buf, Int32(buf.count), 0, false)
        if length < 0 {
            let needed = Int(-length)
            buf = [CChar](repeating: 0, count: needed)
            length = llama_token_to_piece(vocab, token, &buf, Int32(buf.count), 0, false)
        }
        guard length > 0 else { return [] }
        return buf.prefix(Int(length)).map { UInt8(bitPattern: $0) }
    }

    static func fitPromptTokens(full: [llama_token], envelope: [llama_token], maxCount: Int) -> [llama_token] {
        guard full.count > maxCount, maxCount > 0 else { return full }
        guard !envelope.isEmpty, envelope.count < maxCount else { return Array(full.suffix(maxCount)) }
        var prefixCount = 0
        while prefixCount < min(full.count, envelope.count), full[prefixCount] == envelope[prefixCount] {
            prefixCount += 1
        }
        var suffixCount = 0
        let remainingEnvelope = envelope.count - prefixCount
        let remainingFull = full.count - prefixCount
        while suffixCount < min(remainingEnvelope, remainingFull),
              full[full.count - 1 - suffixCount] == envelope[envelope.count - 1 - suffixCount] {
            suffixCount += 1
        }
        let userBudget = max(0, maxCount - prefixCount - suffixCount)
        let userSlice = full[prefixCount..<(full.count - suffixCount)].suffix(userBudget)
        return Array(full.prefix(prefixCount)) + userSlice + full.suffix(suffixCount)
    }
}

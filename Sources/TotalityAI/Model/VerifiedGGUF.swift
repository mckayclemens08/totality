import CryptoKit
import Darwin
import Foundation

struct GGUFFileIdentity: Equatable, Codable, Sendable {
    let device: Int32
    let inode: UInt64
    let size: Int64
    let modifiedSeconds: Int
    let modifiedNanoseconds: Int
    let changedSeconds: Int
    let changedNanoseconds: Int

    init?(at url: URL) {
        var status = stat()
        guard lstat(url.path, &status) == 0 else { return nil }
        self.init(status)
    }

    init?(descriptor: Int32) {
        var status = stat()
        guard fstat(descriptor, &status) == 0 else { return nil }
        self.init(status)
    }

    private init?(_ status: stat) {
        guard status.st_mode & S_IFMT == S_IFREG else { return nil }
        device = status.st_dev
        inode = status.st_ino
        size = status.st_size
        modifiedSeconds = status.st_mtimespec.tv_sec
        modifiedNanoseconds = status.st_mtimespec.tv_nsec
        changedSeconds = status.st_ctimespec.tv_sec
        changedNanoseconds = status.st_ctimespec.tv_nsec
    }
}

struct GGUFVerification: Sendable {
    let byteCount: Int64
    let sha256: String

    init(byteCount: Int64, sha256: String) {
        self.byteCount = byteCount
        self.sha256 = sha256
    }

    init(_ model: LocalOpenModel) {
        self.init(byteCount: model.byteCount, sha256: model.sha256)
    }
}

/// The native loader accepts only a file that passed the pinned digest check for its current identity.
struct VerifiedGGUF: Equatable, Sendable {
    let url: URL
    let identity: GGUFFileIdentity

    fileprivate init(url: URL, identity: GGUFFileIdentity) {
        self.url = url
        self.identity = identity
    }

    func withFile<T>(_ load: (UnsafeMutablePointer<FILE>) throws -> T) throws -> T {
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw LlamaError.modelChanged }
        guard GGUFFileIdentity(descriptor: descriptor) == identity, let file = fdopen(descriptor, "rb") else {
            close(descriptor)
            throw LlamaError.modelChanged
        }
        defer { fclose(file) }
        let loaded = try load(file)
        guard GGUFFileIdentity(descriptor: descriptor) == identity,
              GGUFFileIdentity(at: url) == identity else { throw LlamaError.modelChanged }
        return loaded
    }
}

final class GGUFVerifier: @unchecked Sendable {
    private struct Cached {
        let identity: GGUFFileIdentity
        let passed: Bool
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "app.totality.ai.verify-gguf", qos: .utility)
    private var cache: [LocalOpenModel: Cached] = [:]
    private let requirements: [LocalOpenModel: GGUFVerification]
    /// Where a passed check is remembered across launches, next to the models. A file that's written to
    /// in any way gets a new change time, which nothing can set back, so it's hashed again.
    private let record: URL?

    /// One remembered pass: the file as it was, and the hash it matched.
    private struct Passed: Codable {
        let filename: String
        let sha256: String
        let identity: GGUFFileIdentity
    }

    init(requirements: [LocalOpenModel: GGUFVerification] = [:], record: URL? = nil) {
        self.requirements = requirements
        self.record = record
    }

    private func expected(_ model: LocalOpenModel) -> GGUFVerification {
        requirements[model] ?? GGUFVerification(model)
    }

    private func remembered(_ model: LocalOpenModel, _ identity: GGUFFileIdentity) -> Bool {
        guard let record, let data = try? Data(contentsOf: record),
              let passed = try? JSONDecoder().decode([Passed].self, from: data) else { return false }
        return passed.contains {
            $0.filename == model.filename && $0.sha256 == expected(model).sha256 && $0.identity == identity
        }
    }

    private func remember(_ model: LocalOpenModel, _ identity: GGUFFileIdentity) {
        guard let record else { return }
        var passed = (try? Data(contentsOf: record)).flatMap { try? JSONDecoder().decode([Passed].self, from: $0) } ?? []
        passed.removeAll { $0.filename == model.filename }
        passed.append(Passed(filename: model.filename, sha256: expected(model).sha256, identity: identity))
        try? JSONEncoder().encode(passed).write(to: record, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func cachedFile(_ url: URL, model: LocalOpenModel) -> VerifiedGGUF? {
        guard let identity = GGUFFileIdentity(at: url), cachedResult(model, identity) == true else { return nil }
        return VerifiedGGUF(url: url, identity: identity)
    }

    func verify(_ url: URL, model: LocalOpenModel) async -> VerifiedGGUF? {
        await withCheckedContinuation { continuation in
            queue.async {
                guard let identity = GGUFFileIdentity(at: url) else { return continuation.resume(returning: nil) }
                let known = self.cachedResult(model, identity) ?? (self.remembered(model, identity) ? true : nil)
                let passed = known ?? Self.verify(url, identity: identity, against: self.expected(model))
                guard GGUFFileIdentity(at: url) == identity else { return continuation.resume(returning: nil) }
                self.lock.withLock { self.cache[model] = Cached(identity: identity, passed: passed) }
                if passed, known == nil { self.remember(model, identity) }
                continuation.resume(returning: passed ? VerifiedGGUF(url: url, identity: identity) : nil)
            }
        }
    }

    private func cachedResult(_ model: LocalOpenModel, _ identity: GGUFFileIdentity) -> Bool? {
        lock.withLock {
            guard let cached = cache[model], cached.identity == identity else { return nil }
            return cached.passed
        }
    }

    static func verify(_ url: URL, against expected: GGUFVerification) -> Bool {
        guard let identity = GGUFFileIdentity(at: url) else { return false }
        return verify(url, identity: identity, against: expected) && GGUFFileIdentity(at: url) == identity
    }

    private static func verify(_ url: URL, identity: GGUFFileIdentity, against expected: GGUFVerification) -> Bool {
        guard identity.size == expected.byteCount else { return false }
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return false }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard GGUFFileIdentity(descriptor: descriptor) == identity,
              (try? handle.read(upToCount: 4)) == Data("GGUF".utf8),
              (try? handle.seek(toOffset: 0)) != nil else { return false }
        return sha256Hex(handle) == expected.sha256 && GGUFFileIdentity(descriptor: descriptor) == identity
    }

    /// Read in pieces so the model file does not need to fit in memory while it is hashed.
    static func sha256Hex(_ handle: FileHandle) -> String? {
        var hasher = SHA256()
        while true {
            let chunk: Data?
            do { chunk = try autoreleasepool { try handle.read(upToCount: 4 * 1024 * 1024) } } catch { return nil }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

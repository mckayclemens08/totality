import Foundation
import TotalityCore

/// Ask answering from sources the person picked, with every line cited. Nothing leaves the phone: the sources
/// were opened here and the model runs here.
extension AIModel: SourceAnswering {
    public func answer(_ question: String, from sources: [AskSource],
                       progress: @escaping @MainActor (AskProgress) -> Void) async throws -> CitedAnswer {
        let words = AISecretRedactor.redact(question).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, !sources.isEmpty else { throw SourceAnsweringError.nothingFound }
        progress(.starting)
        guard localModelStatus.isReady else {
            throw SourceAnsweringError.unavailable("Download Ask’s model in Ask Totality, then try again. Your question is saved.")
        }
        for (index, source) in sources.enumerated() {
            progress(.reading(index: index + 1, count: sources.count, title: AISecretRedactor.redact(source.title)))
            await Task.yield()
            try Task.checkCancellation()
        }
        let best = AICitations.rank(words, in: AICitations.passages(sources))
        guard !best.isEmpty else { throw SourceAnsweringError.nothingFound }
        let prompt = AICitations.prompt(words, passages: best, sources: sources)
        let output: String?
        do {
            output = try await passageText(prompt.system, prompt.user)
        } catch is CancellationError {
            throw CancellationError()
        } catch where Self.isOutOfSpace(error) {
            throw SourceAnsweringError.unavailable("Free up space on this phone, then try again. Your question is saved.")
        } catch {
            // The model couldn't run; the passages' own words still answer, each cited.
            return CitedAnswer(lines: AICitations.extract(best))
        }
        guard let output else {
            throw SourceAnsweringError.unavailable("Download Ask’s model in Ask Totality, then try again. Your question is saved.")
        }
        try Task.checkCancellation()
        if output.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().hasPrefix("NOT FOUND") {
            throw SourceAnsweringError.nothingFound
        }
        let lines = AICitations.lines(from: output, passages: best)
        // A reply with no line a passage backs up falls back to the passages' own words, each cited.
        return CitedAnswer(lines: lines.isEmpty ? AICitations.extract(best) : lines)
    }

    nonisolated static func isOutOfSpace(_ error: Error) -> Bool {
        let ns = error as NSError
        return (ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError)
            || (ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOSPC))
    }
}

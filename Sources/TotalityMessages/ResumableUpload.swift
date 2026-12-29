import Foundation
import TotalityCore

/// Chunked, resumable encrypted upload state for large chat attachments (MSG-07).
/// Splits files into fixed chunks (default 1 MB), seals each chunk with `ContentCipher`,
/// and records the acknowledged byte offset so losing signal halfway resumes without restarting.
public struct ResumableUploadPlan: Codable, Equatable, Sendable {
    public static let defaultChunkSize = 1_048_576 // 1 MB
    public static let maxFileBytes = 100 * 1_048_576 // 100 MB (MSG-07)

    public let uploadID: UUID
    public let totalBytes: Int
    public let chunkSize: Int
    public var acknowledgedOffset: Int

    public init(uploadID: UUID = UUID(), totalBytes: Int, chunkSize: Int = defaultChunkSize, acknowledgedOffset: Int = 0) {
        self.uploadID = uploadID
        self.totalBytes = max(0, totalBytes)
        self.chunkSize = max(1, chunkSize)
        self.acknowledgedOffset = max(0, min(totalBytes, acknowledgedOffset))
    }

    public var isComplete: Bool { acknowledgedOffset >= totalBytes }
    public var fractionCompleted: Double {
        guard totalBytes > 0 else { return 1 }
        return Double(acknowledgedOffset) / Double(totalBytes)
    }

    public var nextRange: Range<Int>? {
        guard acknowledgedOffset < totalBytes else { return nil }
        let end = acknowledgedOffset + min(totalBytes - acknowledgedOffset, chunkSize)
        return acknowledgedOffset..<end
    }

    public mutating func advance(to offset: Int) {
        acknowledgedOffset = max(acknowledgedOffset, min(totalBytes, offset))
    }
}

/// Runs a resumable chunked upload, calling `sendChunk` for each unacknowledged slice starting from
/// `plan.acknowledgedOffset`. Stops on failure leaving `plan.acknowledgedOffset` ready to resume.
public enum ResumableUploader {
    public static func upload(
        data: Data,
        plan: inout ResumableUploadPlan,
        key: ObjectKey,
        sendChunk: (_ index: Int, _ offset: Int, _ sealedChunk: Data) async throws -> Void,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        guard plan.totalBytes == data.count, plan.chunkSize > 0,
              (0...data.count).contains(plan.acknowledgedOffset),
              plan.isComplete || plan.acknowledgedOffset.isMultiple(of: plan.chunkSize) else {
            throw MessagesError.failed("The saved upload no longer matches this file.")
        }
        guard data.count <= ResumableUploadPlan.maxFileBytes else {
            throw MessagesError.failed("Files can be up to 100 MB.")
        }
        while let range = plan.nextRange {
            try Task.checkCancellation()
            let index = range.lowerBound / plan.chunkSize
            let slice = data.subdata(in: range)
            let chunkID = chunkObjectID(uploadID: plan.uploadID, index: index)
            let sealed = try ContentCipher.seal(slice, key: key, objectID: chunkID)
            try await sendChunk(index, range.lowerBound, sealed)
            plan.advance(to: range.upperBound)
            progress?(plan.fractionCompleted)
        }
    }

    /// Deterministic per-chunk authenticated object ID derived from the upload UUID and chunk index.
    public static func chunkObjectID(uploadID: UUID, index: Int) -> UUID {
        var bytes = uploadID.uuid
        let idx = UInt32(truncatingIfNeeded: index).bigEndian
        withUnsafeBytes(of: idx) { raw in
            bytes.12 ^= raw[0]
            bytes.13 ^= raw[1]
            bytes.14 ^= raw[2]
            bytes.15 ^= raw[3]
        }
        return UUID(uuid: bytes)
    }
}

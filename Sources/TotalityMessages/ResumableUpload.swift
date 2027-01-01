import CryptoKit
import Foundation
import TotalityCore

/// Chunked, resumable encrypted upload state for large chat attachments (MSG-07).
/// Splits files into fixed chunks (default 1 MB), seals each chunk with `ContentCipher`,
/// and records the acknowledged byte offset so losing signal halfway resumes without restarting.
public struct ResumableUploadPlan: Codable, Equatable, Sendable {
    public static let defaultChunkSize = 1_048_576 // 1 MB
    public static let maxFileBytes = 100 * 1_048_576 // 100 MB (MSG-07)
    /// Off while anyone still has a version that can't read a file sent in parts. This one reads both, and sends
    /// every file whole.
    public static let sendsInParts = false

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

/// Only sealed chunks cross this boundary. Their locations and key travel together
/// as a small, SDK-encrypted attachment after every chunk has been acknowledged.
public protocol ChatChunkTransport: Sendable {
    func uploadSealedChunk(_ bytes: Data) async throws -> String
}

public struct ChatFileManifest: Codable, Sendable {
    public static let suffix = ".totality-parts-v1"
    private let id: UUID
    private let size: Int
    private let key: Data
    private var locations: [String]
    // Stored only in the encrypted checkpoint and manifest. Older manifests
    // remain readable, but an unbound checkpoint must restart from byte zero.
    private let digest: Data?

    private static func validLocation(_ value: String) -> Bool {
        guard value.utf8.count <= 512, value.hasPrefix("mxc://"),
              let url = URLComponents(string: value), url.host?.isEmpty == false,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path.hasPrefix("/"), url.path.count > 1 else { return false }
        let media = url.path.dropFirst()
        return media != "." && media != ".." && !media.contains("/")
    }

    static func prepare(_ bytes: Data, id: UUID, store: ComposerStore,
                        transport: any ChatChunkTransport,
                        progress: @escaping @Sendable (Double) -> Void) async throws -> Data {
        let checkpoint = id.uuidString + suffix
        let chunk = ResumableUploadPlan.defaultChunkSize
        guard !bytes.isEmpty, bytes.count <= ResumableUploadPlan.maxFileBytes else {
            throw MessagesError.failed("Choose a nonempty file up to 100 MB.")
        }
        try Task.checkCancellation()
        let digest = Data(SHA256.hash(data: bytes))
        var manifest: Self
        if let saved = try store.read(checkpoint),
           let prior = try? JSONDecoder().decode(Self.self, from: saved),
           prior.id == id, prior.size == bytes.count, prior.digest == digest,
           prior.locations.count <= (bytes.count + chunk - 1) / chunk,
           prior.locations.allSatisfy(validLocation) {
            manifest = prior
        } else {
            let secret = SymmetricKey(size: .bits256)
            manifest = Self(id: id, size: bytes.count, key: secret.withUnsafeBytes { Data($0) },
                            locations: [], digest: digest)
        }
        var plan = ResumableUploadPlan(uploadID: id, totalBytes: bytes.count,
                                       acknowledgedOffset: manifest.locations.count * chunk)
        progress(plan.fractionCompleted)
        try await ResumableUploader.upload(data: bytes, plan: &plan, key: ObjectKey(bytes: manifest.key),
            sendChunk: { _, _, sealed in
                let location = try await transport.uploadSealedChunk(sealed)
                guard validLocation(location) else { throw MessagesError.failed("Couldn’t save this file.") }
                manifest.locations.append(location)
                try store.write(JSONEncoder().encode(manifest), as: checkpoint)
            }, progress: progress)
        return try JSONEncoder().encode(manifest)
    }

    public static func download(_ data: Data, fetch: @Sendable (String) async throws -> Data) async throws -> Data {
        let invalid = MessagesError.failed("Couldn’t open this file.")
        guard data.count <= 128 * 1024 else { throw invalid }
        let file = try JSONDecoder().decode(Self.self, from: data)
        let chunk = ResumableUploadPlan.defaultChunkSize
        guard file.size > 0, file.size <= ResumableUploadPlan.maxFileBytes,
              file.locations.count == (file.size + chunk - 1) / chunk,
              file.locations.allSatisfy(validLocation) else { throw invalid }
        let key = try ObjectKey(bytes: file.key)
        var result = Data()
        result.reserveCapacity(file.size)
        for (index, location) in file.locations.enumerated() {
            try Task.checkCancellation()
            let sealed = try await fetch(location)
            guard sealed.count <= chunk + 1024 else { throw invalid }
            let object = ResumableUploader.chunkObjectID(uploadID: file.id, index: index)
            let part = try ContentCipher.open(sealed, key: key, objectID: object)
            guard part.count == min(chunk, file.size - result.count) else { throw invalid }
            result.append(part)
        }
        if let digest = file.digest, Data(SHA256.hash(data: result)) != digest { throw invalid }
        return result
    }
}

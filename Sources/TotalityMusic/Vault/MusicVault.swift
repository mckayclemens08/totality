import AVFoundation
import Foundation
import ImageIO
import TotalityCore
import UniformTypeIdentifiers

public enum MusicVaultError: Error, LocalizedError, Equatable {
    case closed
    case emptyAudio
    case fileTooLarge(limitMB: Int)
    case missingAudioBlob(UUID)

    public var errorDescription: String? {
        switch self {
        case .closed: "Sign in to open Music."
        case .emptyAudio: "That audio file appears to be empty."
        case .fileTooLarge(let limitMB): "Audio files must be \(limitMB) MB or smaller."
        case .missingAudioBlob: "That audio file isn't downloaded to this device yet."
        }
    }
}

/// Extracted local audio metadata + EXIF-stripped JPEG artwork (never raw untrusted cover bytes).
public struct ImportedAudioInfo: Sendable {
    public let title: String
    public let artist: String
    public let album: String
    public let duration: TimeInterval
    public let formatLabel: String
    public let artworkJPEG: Data?

    public static func extract(from url: URL, fallbackFilename: String) async -> ImportedAudioInfo {
        let asset = AVURLAsset(url: url)
        var title = URL(fileURLWithPath: fallbackFilename).deletingPathExtension().lastPathComponent
        var artist = ""
        var album = ""
        var rawArt: Data?

        if let metadata = try? await asset.load(.commonMetadata) {
            for item in metadata {
                guard let key = item.commonKey else { continue }
                switch key {
                case .commonKeyTitle:
                    if let s = try? await item.load(.stringValue), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        title = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                case .commonKeyArtist:
                    if let s = try? await item.load(.stringValue) {
                        artist = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                case .commonKeyAlbumName:
                    if let s = try? await item.load(.stringValue) {
                        album = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                case .commonKeyArtwork:
                    if let data = try? await item.load(.dataValue) {
                        rawArt = data
                    }
                default:
                    break
                }
            }
        }

        let loadedDuration = (try? await asset.load(.duration).seconds) ?? 0
        let duration = loadedDuration.isFinite && loadedDuration > 0 ? loadedDuration : 0
        let ext = url.pathExtension.uppercased()
        let formatLabel = ext.isEmpty ? "Audio" : ext
        let cleanArt = rawArt.flatMap(stripAndReencodeJPEG)

        return ImportedAudioInfo(
            title: title.isEmpty ? "Untitled Track" : title,
            artist: artist,
            album: album,
            duration: duration,
            formatLabel: formatLabel,
            artworkJPEG: cleanArt
        )
    }

    private static func stripAndReencodeJPEG(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}

/// Encrypted vault for Totality Music:
/// - `catalog` stores tracks, mixed playlists, and OpenSubsonic server metadata sealed as `musicCatalog`.
/// - Uploaded audio files live chunk-sealed via `ChunkedCipher` (`KeyPurpose.musicAudio`), and cover art
///   lives sealed under `KeyPurpose.musicArt` so one can never pass as the other.
public actor MusicVault {
    public static let catalogSuffix = ".catalog"
    public static let audioSuffix = ".maudio"
    public static let audioMetaSuffix = ".maudiometa"
    public static let artSuffix = ".mart"
    /// 2 GiB per file (MUS-01, matched to sealed store allowance).
    public static let maxUploadBytes = 2 << 30

    public static let sealedPurposes: [String: KeyPurpose] = [
        catalogSuffix: .musicCatalog,
        audioMetaSuffix: .musicCatalog,
        artSuffix: .musicArt,
    ]

    public static let chunkedPurposes: [String: KeyPurpose] = [
        audioSuffix: .musicAudio,
    ]

    private let store: any BlobStore
    private let cacheDirectory: URL?
    private var rootKey: ContentRootKey?
    private var catalogRecord: SealedRecordStore<MusicCatalog>?
    private var pendingCatalog: SealedRecordStore<MusicCatalog>.Pending?

    public init(store: any BlobStore, rootKey: ContentRootKey, cacheDirectory: URL? = nil) {
        self.store = store
        self.rootKey = rootKey
        self.cacheDirectory = cacheDirectory
        self.catalogRecord = SealedRecordStore(
            store: store,
            rootKey: rootKey,
            kind: .musicCatalog,
            label: "music-catalog",
            suffix: Self.catalogSuffix,
            purpose: .musicCatalog
        )
    }

    public func close() {
        rootKey = nil
        catalogRecord = nil
        pendingCatalog = nil
        wipeTemporaryPlaybackFiles()
    }

    public func loadCatalog() throws -> MusicCatalog {
        guard let catalogRecord else { throw MusicVaultError.closed }
        return (try? catalogRecord.load()) ?? MusicCatalog()
    }

    @discardableResult
    public func saveCatalog(_ value: MusicCatalog) throws -> MusicCatalog {
        guard let catalogRecord else { throw MusicVaultError.closed }
        let merged = MusicCatalog.merged(try loadCatalog(), value)
        if merged != (try? catalogRecord.load()) {
            try catalogRecord.write(merged)
        }
        return merged
    }

    /// Imports an unencrypted local audio URL by stripping/parsing metadata into the encrypted catalog
    /// and sealing the audio bytes chunked with `ChunkedCipher` + stripped JPEG artwork separately.
    public func importAudioFile(from sourceURL: URL, metadata: ImportedAudioInfo) throws -> MusicTrack {
        guard let rootKey else { throw MusicVaultError.closed }
        let attrs = try FileManager.default.attributesOfItem(atPath: sourceURL.path)
        let byteCount = (attrs[.size] as? Int) ?? 0
        guard byteCount > 0 else { throw MusicVaultError.emptyAudio }
        guard byteCount <= Self.maxUploadBytes else { throw MusicVaultError.fileTooLarge(limitMB: 2048) }

        let blobID = UUID()
        let audioKey = rootKey.objectKey(for: blobID, purpose: .musicAudio)
        let audioName = blobID.uuidString.lowercased() + Self.audioSuffix

        if let fileStore = store as? FileBlobStore {
            let destURL = try fileStore.location(of: audioName)
            try ChunkedCipher.seal(file: sourceURL, to: destURL, key: audioKey, objectID: blobID)
        } else {
            let plain = try Data(contentsOf: sourceURL)
            let sealed = try ContentCipher.seal(plain, key: audioKey, objectID: blobID)
            try store.write(sealed, as: audioName)
        }

        var artworkID: UUID?
        if let art = metadata.artworkJPEG, !art.isEmpty {
            let artUUID = UUID()
            let artKey = rootKey.objectKey(for: artUUID, purpose: .musicArt)
            let sealedArt = try ContentCipher.seal(art, key: artKey, objectID: artUUID)
            try store.write(sealedArt, as: artUUID.uuidString.lowercased() + Self.artSuffix)
            artworkID = artUUID
        }

        let now = Date()
        let track = MusicTrack(
            title: metadata.title,
            artist: metadata.artist,
            album: metadata.album,
            duration: metadata.duration,
            formatLabel: metadata.formatLabel,
            source: .upload,
            sourceID: blobID.uuidString,
            fileExtension: sourceURL.pathExtension.lowercased(),
            artworkID: artworkID,
            byteCount: byteCount,
            isOfflineSaved: true,
            addedAt: now,
            updatedAt: now
        )

        var catalog = try loadCatalog()
        var added = track
        added.syncAudio = catalog.syncAllUploads
        catalog.tracks.insert(added, at: 0)
        catalog.removedAudioDates[blobID] = nil
        _ = try saveCatalog(catalog)
        return added
    }

    // MARK: Server songs kept on this iPhone

    /// Never synced: the song already lives on the person's own server.
    private static let keptSuffix = ".kept-audio"
    private func keptName(_ id: UUID) -> String { id.uuidString.lowercased() + Self.keptSuffix }

    /// Signing out takes every kept song with it; they come down again from the server.
    public static func removeAllKeptAudio(in store: any BlobStore) {
        for name in (try? store.names()) ?? [] where name.hasSuffix(keptSuffix) { try? store.delete(name) }
    }

    public func hasKeptAudio(for id: UUID) -> Bool { (try? store.exists(keptName(id))) == true }

    public func keptTrackIDs() -> Set<UUID> {
        Set(((try? store.names()) ?? []).compactMap { name in
            name.hasSuffix(Self.keptSuffix) ? UUID(uuidString: String(name.dropLast(Self.keptSuffix.count))) : nil
        })
    }

    public func keepAudio(_ data: Data, for track: MusicTrack) throws {
        guard let rootKey else { throw MusicVaultError.closed }
        let key = rootKey.objectKey(for: track.id, purpose: .musicAudio)
        if let fileStore = store as? FileBlobStore {
            let folder = (cacheDirectory ?? FileManager.default.temporaryDirectory).appendingPathComponent("MusicPlayback", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let plain = folder.appendingPathComponent("\(UUID().uuidString).download")
            defer { try? FileManager.default.removeItem(at: plain) }
            #if os(iOS)
            try data.write(to: plain, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try data.write(to: plain, options: .atomic)
            #endif
            try ChunkedCipher.seal(file: plain, to: fileStore.location(of: keptName(track.id)), key: key, objectID: track.id)
        } else {
            try store.write(ContentCipher.seal(data, key: key, objectID: track.id), as: keptName(track.id))
        }
    }

    public func removeKeptAudio(for id: UUID) { try? store.delete(keptName(id)) }

    /// Decrypts a sealed track into a protected temporary file for `AVAudioFile` / `AVAudioEngine` playback.
    public func preparePlayableFile(for track: MusicTrack) throws -> URL {
        guard let rootKey else { throw MusicVaultError.closed }
        let kept = track.source == .openSubsonic
        guard let blobID = kept ? track.id : UUID(uuidString: track.sourceID) else {
            throw MusicVaultError.missingAudioBlob(track.id)
        }
        let audioName = kept ? keptName(blobID) : blobID.uuidString.lowercased() + Self.audioSuffix
        guard (try? store.exists(audioName)) == true else { throw MusicVaultError.missingAudioBlob(blobID) }

        let tempDir = (cacheDirectory ?? FileManager.default.temporaryDirectory).appendingPathComponent("MusicPlayback", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let ext = track.fileExtension.isEmpty ? "m4a" : track.fileExtension
        let outURL = tempDir.appendingPathComponent("\(track.id.uuidString).\(ext)")

        let key = rootKey.objectKey(for: blobID, purpose: .musicAudio)
        if let fileStore = store as? FileBlobStore {
            let sealedURL = try fileStore.location(of: audioName)
            let reader = try ChunkedCipher.Reader(file: sealedURL, key: key, objectID: blobID, keepChunks: 2)
            try reader.copyPlain(to: outURL)
        } else if let sealed = try store.read(audioName) {
            let plain = try ContentCipher.open(sealed, key: key, objectID: blobID)
            try plain.write(to: outURL, options: .atomic)
        }
        return outURL
    }

    public func loadArtwork(for track: MusicTrack) -> Data? {
        guard let rootKey, let artID = track.artworkID else { return nil }
        let name = artID.uuidString.lowercased() + Self.artSuffix
        guard let sealed = try? store.read(name) else { return nil }
        let key = rootKey.objectKey(for: artID, purpose: .musicArt)
        return try? ContentCipher.open(sealed, key: key, objectID: artID)
    }

    public func deleteUploadedBlobs(for track: MusicTrack) {
        if let blobID = UUID(uuidString: track.sourceID) {
            try? store.delete(blobID.uuidString.lowercased() + Self.audioSuffix)
            try? store.delete(blobID.uuidString.lowercased() + Self.audioMetaSuffix)
        }
        if let artID = track.artworkID {
            try? store.delete(artID.uuidString.lowercased() + Self.artSuffix)
        }
    }

    public func wipeTemporaryPlaybackFiles() {
        Self.wipePlaybackFiles(in: cacheDirectory ?? FileManager.default.temporaryDirectory)
    }

    public static func wipePlaybackFiles(in folder: URL) {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("MusicPlayback", isDirectory: true))
    }
}

extension MusicVault: SyncArea {
    private struct AudioSyncMeta: Codable, Sendable {
        let blobID: UUID
    }

    public nonisolated var kinds: Set<ContentKind> { [.musicCatalog, .audio] }

    private func audioName(_ id: UUID) -> String { id.uuidString.lowercased() + Self.audioSuffix }
    private func audioMetaName(_ id: UUID) -> String { id.uuidString.lowercased() + Self.audioMetaSuffix }

    private func persistedAudioMeta(for id: UUID, rootKey: ContentRootKey) throws -> Data {
        let name = audioMetaName(id)
        if let existing = try store.read(name) { return existing }
        let sealed = try ContentCipher.seal(
            JSONEncoder().encode(AudioSyncMeta(blobID: id)),
            key: rootKey.objectKey(for: id, purpose: .musicCatalog),
            objectID: id
        )
        try store.write(sealed, as: name)
        return sealed
    }

    private func syncedAudioIDs() -> Set<UUID> {
        guard let catalog = try? loadCatalog() else { return [] }
        return Set(catalog.tracks.compactMap { track in
            // Individual track opt-out always overrides `syncAllUploads` (MUS-01).
            guard track.source == .upload, track.syncAudio,
                  let blobID = UUID(uuidString: track.sourceID)
            else { return nil }
            return blobID
        })
    }

    public func hasAudioFile(for track: MusicTrack) -> Bool {
        guard track.source == .upload, let blobID = UUID(uuidString: track.sourceID) else { return false }
        return (try? store.exists(audioName(blobID))) == true
    }

    public func sealedObjectIDs() throws -> [UUID] {
        guard let catalogRecord else { return [] }
        var ids = try catalogRecord.ids()
        for blobID in syncedAudioIDs() where (try? store.exists(audioName(blobID))) == true {
            ids.append(blobID)
        }
        return ids
    }

    public func sealedHash(of id: UUID) throws -> String? {
        try sealedObject(id)?.hash
    }

    public func sealedObject(_ id: UUID) throws -> SealedObject? {
        if let catalogRecord, (try? catalogRecord.ids().contains(id)) == true {
            return try catalogRecord.object(id)
        }
        // Opted-out audio returns no sync object so SyncEngine deletes the server copy while keeping the local file.
        guard let rootKey, syncedAudioIDs().contains(id) else { return nil }
        let fileName = audioName(id)
        guard (try? store.exists(fileName)) == true else { return nil }
        let meta = try persistedAudioMeta(for: id, rootKey: rootKey)
        if let fileStore = store as? FileBlobStore {
            let url = try fileStore.location(of: fileName)
            return SealedObject(id: id, kind: .audio, meta: meta, bodyFile: try SealedFile(reading: url))
        }
        return SealedObject(id: id, kind: .audio, meta: meta, body: try store.read(fileName))
    }

    public func verifiedObject(_ id: UUID) throws -> SealedObject? {
        if let catalogRecord, (try? catalogRecord.ids().contains(id)) == true {
            return try catalogRecord.verified(id)
        }
        guard let rootKey, let object = try sealedObject(id), object.kind == .audio else { return nil }
        try verifyAudio(object, rootKey: rootKey)
        return object
    }

    public func store(_ object: SealedObject, ifLocalHash expected: String?) throws {
        guard let catalogRecord, let rootKey else { throw MusicVaultError.closed }
        if object.kind == .musicCatalog {
            try catalogRecord.take(object, ifLocalHash: expected, pending: &pendingCatalog)
            return
        }
        guard object.kind == .audio else { throw CryptoError.authenticationFailed }
        guard try sealedHash(of: object.id) == expected else { throw SyncError.changedLocally }
        try verifyAudio(object, rootKey: rootKey)
        let destName = audioName(object.id)
        if let file = object.bodyFile, let fileStore = store as? FileBlobStore {
            let destURL = try fileStore.location(of: destName)
            if file.url.standardizedFileURL != destURL.standardizedFileURL {
                let tmp = destURL.appendingPathExtension("incoming")
                try? FileManager.default.removeItem(at: tmp)
                try FileManager.default.copyItem(at: file.url, to: tmp)
                if FileManager.default.fileExists(atPath: destURL.path) {
                    _ = try FileManager.default.replaceItemAt(destURL, withItemAt: tmp)
                } else {
                    try FileManager.default.moveItem(at: tmp, to: destURL)
                }
            }
        } else if let body = object.body {
            try store.write(body, as: destName)
        } else {
            throw CryptoError.malformedCiphertext
        }
        try store.write(object.meta, as: audioMetaName(object.id))
    }

    public func removeObject(_ id: UUID, ifLocalHash expected: String) throws {
        guard (try? catalogRecord?.ids().contains(id)) != true else { return }
        guard try sealedHash(of: id) == expected else { throw SyncError.changedLocally }
        try? store.delete(audioName(id))
        try? store.delete(audioMetaName(id))
    }

    public func deletedObjectIDs() throws -> Set<UUID> {
        guard let catalog = try? loadCatalog() else { return [] }
        let active = syncedAudioIDs()
        return Set(catalog.removedAudioDates.keys).subtracting(active)
    }

    public func clearDeletion(_ id: UUID) throws {
        guard var catalog = try? loadCatalog(), catalog.removedAudioDates[id] != nil else { return }
        catalog.removedAudioDates[id] = nil
        try catalogRecord?.write(catalog)
    }

    public func resolveConflict(local: SealedObject, remote: SealedObject) throws -> ConflictResolution {
        guard let catalogRecord else { throw MusicVaultError.closed }
        if local.kind == .musicCatalog, remote.kind == .musicCatalog {
            pendingCatalog = try catalogRecord.conflict(local: local, remote: remote)
            return .keepRemote
        }
        return .keepLocal
    }

    public func emptyOldTrash() throws {}

    private func verifyAudio(_ object: SealedObject, rootKey: ContentRootKey) throws {
        guard object.kind == .audio else { throw CryptoError.authenticationFailed }
        let plainMeta = try ContentCipher.open(
            object.meta, key: rootKey.objectKey(for: object.id, purpose: .musicCatalog), objectID: object.id
        )
        let decoded = try JSONDecoder().decode(AudioSyncMeta.self, from: plainMeta)
        guard decoded.blobID == object.id else { throw CryptoError.authenticationFailed }
        let key = rootKey.objectKey(for: object.id, purpose: .musicAudio)
        if let file = object.bodyFile {
            let reader = try ChunkedCipher.Reader(file: file.url, key: key, objectID: object.id, keepChunks: 1)
            try reader.verifyAll()
        } else if let body = object.body {
            if body.first == ChunkedCipher.version {
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("verify-\(UUID().uuidString).maudio")
                defer { try? FileManager.default.removeItem(at: tmp) }
                try body.write(to: tmp, options: .atomic)
                let reader = try ChunkedCipher.Reader(file: tmp, key: key, objectID: object.id, keepChunks: 1)
                try reader.verifyAll()
            } else {
                _ = try ContentCipher.open(body, key: key, objectID: object.id)
            }
        } else {
            throw CryptoError.malformedCiphertext
        }
        try store.write(object.meta, as: audioMetaName(object.id))
    }
}

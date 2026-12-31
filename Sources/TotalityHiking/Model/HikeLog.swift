import Foundation
import TotalityCore

public enum HikingError: Error, Equatable {
    case closed, offline, failed, badAnswer
}

/// Everything Hiking keeps, sealed with the content key: hikes, saved trails, trail groups and trip
/// templates sync across devices; the nearby cache and active recording draft stay on this iPhone.
public actor HikeLog {
    public static let hikeSuffix = ".hike"
    public static let trailSuffix = ".hiketrail"
    public static let cacheSuffix = ".hikecache"
    public static let recordingSuffix = ".hikerecording"
    public static let groupsSuffix = ".hikegroups"
    public static let templateSuffix = ".hiketemplate"
    public static let trashLifetime: TimeInterval = 30 * 24 * 60 * 60
    private static let deletionSuffix = ".hikedel"
    private static let trashSuffix = ".trash"
    private static let trashStampSuffix = ".hiketrashed"

    /// How a key move finds each blob to seal again.
    public static let sealedPurposes: [String: KeyPurpose] = [
        hikeSuffix: .hike,
        trailSuffix: .hikeTrail,
        cacheSuffix: .hikeCache,
        recordingSuffix: .hikeRecording,
        groupsSuffix: .hikeGroups,
        templateSuffix: .hikeTemplate,
        hikeSuffix + trashSuffix: .hike,
        trailSuffix + trashSuffix: .hikeTrail,
        templateSuffix + trashSuffix: .hikeTemplate,
    ]

    private let store: any BlobStore
    private let rootKey: ContentRootKey
    private var isClosed = false

    public init(store: any BlobStore, rootKey: ContentRootKey) {
        self.store = store
        self.rootKey = rootKey
    }

    // MARK: Hikes

    public func hikes() -> [Hike] {
        let names = (try? store.names()) ?? []
        return names.compactMap { name -> Hike? in
            guard name.hasSuffix(Self.hikeSuffix), let id = UUID(uuidString: String(name.dropLast(Self.hikeSuffix.count))) else { return nil }
            return open(name, id: id, purpose: .hike)
        }
        .sorted { $0.startedAt > $1.startedAt }
    }

    func attachableHikes() throws -> [Hike] {
        guard !isClosed else { throw HikingError.closed }
        return hikes()
    }

    public func save(_ hike: Hike) throws {
        try store.delete(deletionName(hike.id))
        try write(hike, id: hike.id, purpose: .hike, suffix: Self.hikeSuffix)
    }

    public func delete(hike id: UUID) throws {
        guard !isClosed else { throw HikingError.closed }
        try store.write(Data(), as: deletionName(id))
        try store.delete(name(id, Self.hikeSuffix))
    }

    // MARK: Saved trails

    public func savedTrails() -> [Trail] {
        let names = (try? store.names()) ?? []
        return names.compactMap { name -> Trail? in
            guard name.hasSuffix(Self.trailSuffix), let id = UUID(uuidString: String(name.dropLast(Self.trailSuffix.count))) else { return nil }
            return open(name, id: id, purpose: .hikeTrail)
        }
        .sorted { ($0.savedAt ?? .distantPast) > ($1.savedAt ?? .distantPast) }
    }

    public func save(_ trail: Trail) throws {
        let id = trailID(trail.id)
        try store.delete(deletionName(id))
        try write(trail, id: id, purpose: .hikeTrail, suffix: Self.trailSuffix)
    }

    public func forget(trail id: String) throws {
        guard !isClosed else { throw HikingError.closed }
        let blobID = trailID(id)
        try store.write(Data(), as: deletionName(blobID))
        try store.delete(name(blobID, Self.trailSuffix))
    }

    /// How many hike blobs are there but won't open, for "Couldn't open 2 hikes".
    public func unreadableHikeCount() -> Int {
        let names = (try? store.names()) ?? []
        let all = names.filter { $0.hasSuffix(Self.hikeSuffix) }.count
        return max(0, all - hikes().count)
    }

    // MARK: Groups

    private func groupsRecord() -> HikeGroupsRecord {
        let id = groupsID
        guard let sealed = try? store.read(name(id, Self.groupsSuffix)) else { return HikeGroupsRecord() }
        let key = rootKey.objectKey(for: id, purpose: .hikeGroups)
        guard let plain = try? ContentCipher.open(sealed, key: key, objectID: id) else { return HikeGroupsRecord() }
        if let record = try? JSONDecoder().decode(HikeGroupsRecord.self, from: plain) { return record }
        if let legacy = try? JSONDecoder().decode([HikeGroup].self, from: plain) {
            return HikeGroupsRecord(groups: legacy)
        }
        return HikeGroupsRecord()
    }

    /// The groups, in the order the person made them. One sealed blob, named by an ID derived from the key.
    public func groups() -> [HikeGroup] {
        groupsRecord().groups
    }

    public func saveGroups(_ groups: [HikeGroup], now: Date = Date()) throws {
        var existing = groupsRecord()
        let nextIDs = Set(groups.map(\.id))
        for old in existing.groups where !nextIDs.contains(old.id) {
            existing.removed[old.id] = now
        }
        let stamped = groups.map { group -> HikeGroup in
            var copy = group
            if let old = existing.groups.first(where: { $0.id == group.id }), old.name == group.name {
                copy.updatedAt = old.updatedAt ?? now
            } else {
                copy.updatedAt = now
            }
            existing.removed[group.id] = nil
            return copy
        }
        try write(HikeGroupsRecord(groups: stamped, removed: existing.removed), id: groupsID, purpose: .hikeGroups, suffix: Self.groupsSuffix)
    }

    // MARK: Trip templates

    public func templates() -> [TripTemplate] {
        let names = (try? store.names()) ?? []
        return names.compactMap { name -> TripTemplate? in
            guard name.hasSuffix(Self.templateSuffix),
                  let id = UUID(uuidString: String(name.dropLast(Self.templateSuffix.count))) else { return nil }
            return open(name, id: id, purpose: .hikeTemplate)
        }
        .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    public func unreadableTemplateCount() -> Int {
        let names = (try? store.names()) ?? []
        return max(0, names.filter { $0.hasSuffix(Self.templateSuffix) }.count - templates().count)
    }

    public func save(_ template: TripTemplate) throws {
        try store.delete(deletionName(template.id))
        try write(template, id: template.id, purpose: .hikeTemplate, suffix: Self.templateSuffix)
    }

    public func delete(template id: UUID) throws {
        guard !isClosed else { throw HikingError.closed }
        try store.write(Data(), as: deletionName(id))
        try store.delete(name(id, Self.templateSuffix))
    }

    // MARK: Active recording draft (GAP-75, device-only)

    public func loadDraft() -> RecordingDraft? {
        let id = recordingID
        return open(name(id, Self.recordingSuffix), id: id, purpose: .hikeRecording)
    }

    public func saveDraft(_ draft: RecordingDraft) throws {
        try write(draft, id: recordingID, purpose: .hikeRecording, suffix: Self.recordingSuffix)
    }

    public func clearDraft() throws {
        guard !isClosed else { throw HikingError.closed }
        try store.delete(name(recordingID, Self.recordingSuffix))
    }

    // MARK: Nearby

    public func nearby() -> NearbyTrails? {
        let id = cacheID
        return open(name(id, Self.cacheSuffix), id: id, purpose: .hikeCache)
    }

    /// The kept list for the area `here` is in, if there is one.
    public func nearby(around here: GeoPoint) -> NearbyTrails? {
        guard let newest = nearby() else { return nil }
        return ([newest] + (newest.earlier ?? [])).first { $0.around.distance(to: here.rough) < NearbyTrails.areaRadius }
    }

    public func keep(_ nearby: NearbyTrails) throws {
        var kept = nearby
        let before = self.nearby().map { [$0] + ($0.earlier ?? []) } ?? []
        kept.earlier = before.filter { $0.around.distance(to: nearby.around) >= NearbyTrails.areaRadius }
            .prefix(NearbyTrails.areaLimit - 1).map { area in
                var plain = area
                plain.earlier = nil
                return plain
            }
        try write(kept, id: cacheID, purpose: .hikeCache, suffix: Self.cacheSuffix)
    }

    /// Refuses all further writes, for a key move.
    public func close() {
        isClosed = true
    }

    // MARK: Sealing

    private var groupsID: UUID { rootKey.derivedID(from: "hike-groups:all") }
    private var cacheID: UUID { rootKey.derivedID(from: "hike-cache:nearby") }
    private var recordingID: UUID { rootKey.derivedID(from: "hike-recording:active") }
    private func trailID(_ osmID: String) -> UUID { rootKey.derivedID(from: "hike-trail:\(osmID)") }
    private func name(_ id: UUID, _ suffix: String) -> String { id.uuidString.lowercased() + suffix }
    private func deletionName(_ id: UUID) -> String { id.uuidString.lowercased() + Self.deletionSuffix }
    private func trashStampName(_ id: UUID) -> String { id.uuidString.lowercased() + Self.trashStampSuffix }

    private func open<T: Decodable>(_ name: String, id: UUID, purpose: KeyPurpose) -> T? {
        guard let sealed = try? store.read(name) else { return nil }
        let key = rootKey.objectKey(for: id, purpose: purpose)
        return (try? ContentCipher.open(sealed, key: key, objectID: id)).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private func write<T: Encodable>(_ value: T, id: UUID, purpose: KeyPurpose, suffix: String) throws {
        guard !isClosed else { throw HikingError.closed }
        let key = rootKey.objectKey(for: id, purpose: purpose)
        try store.write(try ContentCipher.seal(JSONEncoder().encode(value), key: key, objectID: id), as: name(id, suffix))
    }
}

extension HikeLog: SyncArea {
    public nonisolated var kinds: Set<ContentKind> { [.hike, .hikeTrail, .hikeGroups, .hikeTemplate] }

    private static let syncedKinds: [(suffix: String, kind: ContentKind, purpose: KeyPurpose)] = [
        (hikeSuffix, .hike, .hike),
        (trailSuffix, .hikeTrail, .hikeTrail),
        (groupsSuffix, .hikeGroups, .hikeGroups),
        (templateSuffix, .hikeTemplate, .hikeTemplate),
    ]

    private func entry(for kind: ContentKind) -> (suffix: String, kind: ContentKind, purpose: KeyPurpose)? {
        Self.syncedKinds.first { $0.kind == kind }
    }

    private func locate(_ id: UUID) -> (suffix: String, kind: ContentKind, purpose: KeyPurpose)? {
        for item in Self.syncedKinds where (try? store.exists(name(id, item.suffix))) == true {
            return item
        }
        return nil
    }

    public func sealedObjectIDs() throws -> [UUID] {
        if !isClosed {
            for id in try deletedObjectIDs() {
                for item in Self.syncedKinds where (try? store.exists(name(id, item.suffix))) == true {
                    try store.delete(name(id, item.suffix))
                }
            }
        }
        var ids = Set<UUID>()
        for file in try store.names() {
            for item in Self.syncedKinds where file.hasSuffix(item.suffix) {
                if let id = UUID(uuidString: String(file.dropLast(item.suffix.count))) {
                    ids.insert(id)
                }
            }
        }
        return Array(ids)
    }

    public func sealedHash(of id: UUID) throws -> String? {
        try sealedObject(id)?.hash
    }

    public func sealedObject(_ id: UUID) throws -> SealedObject? {
        guard let item = locate(id), let sealed = try store.read(name(id, item.suffix)) else { return nil }
        return SealedObject(id: id, kind: item.kind, meta: sealed, body: nil)
    }

    public func verifiedObject(_ id: UUID) throws -> SealedObject? {
        guard let object = try sealedObject(id) else { return nil }
        try verify(object)
        return object
    }

    public func store(_ object: SealedObject, ifLocalHash expected: String?) throws {
        guard !isClosed else { throw HikingError.closed }
        guard let item = entry(for: object.kind) else { throw CryptoError.authenticationFailed }
        guard try sealedHash(of: object.id) == expected else { throw SyncError.changedLocally }
        if expected == nil, try store.read(deletionName(object.id)) != nil { throw SyncError.changedLocally }
        try verify(object)
        try store.write(object.meta, as: name(object.id, item.suffix))
    }

    public func removeObject(_ id: UUID, ifLocalHash expected: String) throws {
        guard !isClosed else { throw HikingError.closed }
        guard try sealedHash(of: id) == expected else { throw SyncError.changedLocally }
        guard let item = locate(id), let sealed = try store.read(name(id, item.suffix)) else { return }
        if item.kind == .hikeGroups { return }
        try store.write(Data(ISO8601DateFormatter().string(from: Date()).utf8), as: trashStampName(id))
        try store.write(sealed, as: name(id, item.suffix + Self.trashSuffix))
        try store.delete(name(id, item.suffix))
    }

    public func deletedObjectIDs() throws -> Set<UUID> {
        Set(try store.names().compactMap { file in
            file.hasSuffix(Self.deletionSuffix) ? UUID(uuidString: String(file.dropLast(Self.deletionSuffix.count))) : nil
        })
    }

    public func clearDeletion(_ id: UUID) throws {
        try store.delete(deletionName(id))
    }

    public func resolveConflict(local: SealedObject, remote: SealedObject) throws -> ConflictResolution {
        guard local.kind == remote.kind else { throw CryptoError.authenticationFailed }
        switch local.kind {
        case .hike:
            let mine: Hike = try decodeVerified(local)
            let theirs: Hike = try decodeVerified(remote)
            return mine.effectiveUpdatedAt >= theirs.effectiveUpdatedAt ? .keepLocal : .keepRemote
        case .hikeTrail:
            let mine: Trail = try decodeVerified(local)
            let theirs: Trail = try decodeVerified(remote)
            return (mine.savedAt ?? .distantPast) >= (theirs.savedAt ?? .distantPast) ? .keepLocal : .keepRemote
        case .hikeTemplate:
            let mine: TripTemplate = try decodeVerified(local)
            let theirs: TripTemplate = try decodeVerified(remote)
            return mine.updatedAt >= theirs.updatedAt ? .keepLocal : .keepRemote
        case .hikeGroups:
            let mine = decodeGroups(local)
            let theirs = decodeGroups(remote)
            let merged = HikeGroupsRecord.merged(mine, theirs)
            let sealed = try ContentCipher.seal(
                JSONEncoder().encode(merged),
                key: rootKey.objectKey(for: local.id, purpose: .hikeGroups),
                objectID: local.id
            )
            return .keepMerged(SealedObject(id: local.id, kind: .hikeGroups, meta: sealed, body: nil))
        default:
            throw CryptoError.authenticationFailed
        }
    }

    public func emptyOldTrash() throws {
        guard !isClosed else { return }
        let formatter = ISO8601DateFormatter()
        for file in try store.names() where file.hasSuffix(Self.trashStampSuffix) {
            guard let id = UUID(uuidString: String(file.dropLast(Self.trashStampSuffix.count))),
                  let stamp = try store.read(file),
                  let date = formatter.date(from: String(decoding: stamp, as: UTF8.self)),
                  Date().timeIntervalSince(date) > Self.trashLifetime
            else { continue }
            for item in Self.syncedKinds {
                try store.delete(name(id, item.suffix + Self.trashSuffix))
            }
            try store.delete(file)
        }
    }

    private func verify(_ object: SealedObject) throws {
        switch object.kind {
        case .hike:
            let _: Hike = try decodeVerified(object)
        case .hikeTrail:
            let _: Trail = try decodeVerified(object)
        case .hikeTemplate:
            let _: TripTemplate = try decodeVerified(object)
        case .hikeGroups:
            let plain = try ContentCipher.open(
                object.meta, key: rootKey.objectKey(for: object.id, purpose: .hikeGroups), objectID: object.id
            )
            if (try? JSONDecoder().decode(HikeGroupsRecord.self, from: plain)) == nil,
               (try? JSONDecoder().decode([HikeGroup].self, from: plain)) == nil {
                throw CryptoError.authenticationFailed
            }
        default:
            throw CryptoError.authenticationFailed
        }
    }

    private func decodeVerified<T: Decodable>(_ object: SealedObject) throws -> T {
        guard let item = entry(for: object.kind) else { throw CryptoError.authenticationFailed }
        let plain = try ContentCipher.open(
            object.meta, key: rootKey.objectKey(for: object.id, purpose: item.purpose), objectID: object.id
        )
        return try JSONDecoder().decode(T.self, from: plain)
    }

    private func decodeGroups(_ object: SealedObject) -> HikeGroupsRecord {
        guard let plain = try? ContentCipher.open(
            object.meta, key: rootKey.objectKey(for: object.id, purpose: .hikeGroups), objectID: object.id
        ) else { return HikeGroupsRecord() }
        if let record = try? JSONDecoder().decode(HikeGroupsRecord.self, from: plain) { return record }
        if let legacy = try? JSONDecoder().decode([HikeGroup].self, from: plain) {
            return HikeGroupsRecord(groups: legacy)
        }
        return HikeGroupsRecord()
    }
}

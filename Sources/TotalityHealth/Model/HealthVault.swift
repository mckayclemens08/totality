import Foundation
import TotalityCore

public enum HealthVaultError: Error, Equatable {
    case closed, mismatched
}

/// Health's own things, synced (issue 304, answer 6): workouts, routines, the food diary by day, the
/// person's own foods and exercises, and the goals. Each is one sealed blob (kind `health_item`, purpose
/// `healthItem`) whose name holds only its ID, so the device and the server see how many items there are and
/// their sizes, never which is a meal or a workout. Apple Health's own numbers are never stored here.
///
/// A day, the library and the goals have IDs worked out from the key and a label, so every device of one
/// person writes the same item. A key move can leave a second copy under the new key's ID on a device that
/// hadn't synced; every copy is read and merged, and writes go to the one already there.
public actor HealthVault {
    public static let suffix = ".healthitem"
    public static let sealedPurposes: [String: KeyPurpose] = [suffix: .healthItem, suffix + ".trash": .healthItem]
    public static let trashLifetime: TimeInterval = 30 * 24 * 60 * 60

    private let store: any BlobStore
    private let rootKey: ContentRootKey
    private var isClosed = false
    private var hashes: [UUID: String] = [:]
    /// Where each labelled item was found, so a write lands on the copy that's there.
    private var labelled: [String: UUID] = [:]

    public init(store: any BlobStore, rootKey: ContentRootKey) {
        self.store = store
        self.rootKey = rootKey
    }

    public func close() {
        isClosed = true
    }

    private func name(_ id: UUID) -> String { id.uuidString.lowercased() + Self.suffix }
    private func deletionName(_ id: UUID) -> String { "\(id.uuidString.lowercased()).deleted" }
    private func trashStampName(_ id: UUID) -> String { "\(id.uuidString.lowercased()).trashed" }

    private func seal(_ item: HealthItem, id: UUID) throws -> Data {
        try ContentCipher.seal(JSONEncoder().encode(item), key: rootKey.objectKey(for: id, purpose: .healthItem), objectID: id)
    }

    private func open(_ sealed: Data, id: UUID) throws -> HealthItem {
        let item = try JSONDecoder().decode(
            HealthItem.self, from: ContentCipher.open(sealed, key: rootKey.objectKey(for: id, purpose: .healthItem), objectID: id)
        )
        switch item {
        case .workout(let workout) where workout.id != id: throw HealthVaultError.mismatched
        case .routine(let routine) where routine.id != id: throw HealthVaultError.mismatched
        default: return item
        }
    }

    private static func label(of item: HealthItem) -> String? {
        switch item {
        case .foodDay(let day): "health-food-day:" + day.day
        case .library: "health-library"
        case .settings: "health-settings"
        case .workout, .routine: nil
        }
    }

    // The labels give IDs with the key. Never change them, or devices stop finding each other's items.
    private func id(for item: HealthItem) -> UUID {
        switch item {
        case .workout(let workout): return workout.id
        case .routine(let routine): return routine.id
        default:
            let label = Self.label(of: item)!
            return labelled[label] ?? rootKey.derivedID(from: label)
        }
    }

    private func ids() throws -> [UUID] {
        try store.names().compactMap { file in
            file.hasSuffix(Self.suffix) ? UUID(uuidString: String(file.dropLast(Self.suffix.count))) : nil
        }.sorted { $0.uuidString < $1.uuidString }
    }

    func attachableWorkouts() throws -> [Workout] {
        guard !isClosed else { throw HealthVaultError.closed }
        return try everything().workouts.filter { try $0.isFinished && !store.exists(deletionName($0.id)) }
    }

    /// Everything that opens, with copies of the same day, library or goals merged.
    public func everything() throws -> HealthContents {
        var contents = HealthContents()
        labelled = [:]
        for id in try ids() {
            let item: HealthItem
            do {
                guard let sealed = try store.read(name(id)) else { continue }
                item = try open(sealed, id: id)
            } catch is CryptoError, is DecodingError, is HealthVaultError {
                contents.unreadable += 1
                continue
            }
            if let label = Self.label(of: item), labelled[label] == nil { labelled[label] = id }
            switch item {
            case .workout(let workout): contents.workouts.append(workout)
            case .routine(let routine): contents.routines.append(routine)
            case .foodDay(let day): contents.days[day.day] = contents.days[day.day].map { FoodDay.merged($0, day) } ?? day
            case .library(let library): contents.library = HealthLibrary.merged(contents.library, library)
            case .settings(let settings):
                if let kept = contents.settings, kept.updatedAt >= settings.updatedAt { continue }
                contents.settings = settings
            }
        }
        contents.workouts.sort { $0.startedAt > $1.startedAt }
        contents.routines.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return contents
    }

    public func save(_ item: HealthItem) throws {
        guard !isClosed else { throw HealthVaultError.closed }
        let id = id(for: item)
        if let label = Self.label(of: item) { labelled[label] = id }
        hashes[id] = nil
        try store.write(try seal(item, id: id), as: name(id))
    }

    /// Deletes a workout or routine for good, here and, at the next sync, everywhere.
    public func delete(_ id: UUID) throws {
        guard !isClosed else { throw HealthVaultError.closed }
        // The record goes first, so a crash can't lose the fact that this was deleted on purpose.
        try store.write(Data(), as: deletionName(id))
        try store.delete(name(id))
        hashes[id] = nil
    }
}

extension HealthVault: SyncArea {
    public nonisolated var kinds: Set<ContentKind> { [.healthItem] }

    public func sealedObjectIDs() throws -> [UUID] {
        // A crash can stop a delete halfway. The record says what was meant, so finish it.
        if !isClosed {
            for id in try deletedObjectIDs() where try store.exists(name(id)) {
                try store.delete(name(id))
                hashes[id] = nil
            }
        }
        return try ids()
    }

    public func sealedHash(of id: UUID) throws -> String? {
        if let known = hashes[id] { return known }
        let hash = try sealedObject(id)?.hash
        hashes[id] = hash
        return hash
    }

    public func sealedObject(_ id: UUID) throws -> SealedObject? {
        try store.read(name(id)).map { SealedObject(id: id, kind: .healthItem, meta: $0, body: nil) }
    }

    public func verifiedObject(_ id: UUID) throws -> SealedObject? {
        guard let object = try sealedObject(id) else { return nil }
        try check(object)
        return object
    }

    public func store(_ object: SealedObject, ifLocalHash expected: String?) throws {
        guard !isClosed else { throw HealthVaultError.closed }
        guard try sealedHash(of: object.id) == expected else { throw SyncError.changedLocally }
        if expected == nil, try store.read(deletionName(object.id)) != nil { throw SyncError.changedLocally }
        let item = try check(object)
        try store.write(object.meta, as: name(object.id))
        hashes[object.id] = nil
        if let label = Self.label(of: item), labelled[label] == nil { labelled[label] = object.id }
    }

    public func removeObject(_ id: UUID, ifLocalHash expected: String) throws {
        guard !isClosed else { throw HealthVaultError.closed }
        guard try sealedHash(of: id) == expected else { throw SyncError.changedLocally }
        guard let sealed = try store.read(name(id)) else { return }
        // The stamp goes first, so a crash can't leave trash that's never cleaned up.
        try store.write(Data(ISO8601DateFormatter().string(from: Date()).utf8), as: trashStampName(id))
        try store.write(sealed, as: name(id) + ".trash")
        try store.delete(name(id))
        hashes[id] = nil
        labelled = labelled.filter { $0.value != id }
    }

    public func emptyOldTrash() throws {
        guard !isClosed else { return }
        let formatter = ISO8601DateFormatter()
        for file in try store.names() where file.hasSuffix(".trashed") {
            guard let id = UUID(uuidString: String(file.dropLast(".trashed".count))),
                  let stamp = try store.read(file), let date = formatter.date(from: String(decoding: stamp, as: UTF8.self)),
                  Date().timeIntervalSince(date) > Self.trashLifetime
            else { continue }
            try store.delete(name(id) + ".trash")
            try store.delete(file)
        }
    }

    public func deletedObjectIDs() throws -> Set<UUID> {
        Set(try store.names().compactMap { file in
            file.hasSuffix(".deleted") ? UUID(uuidString: String(file.dropLast(".deleted".count))) : nil
        })
    }

    public func clearDeletion(_ id: UUID) throws {
        try store.delete(deletionName(id))
    }

    /// Days, the library and goals merge, so nothing either side added is lost; a workout or routine keeps
    /// the newer whole. A merge that equals one side is that side.
    public func resolveConflict(local: SealedObject, remote: SealedObject) throws -> ConflictResolution {
        let mine = try check(local), theirs = try check(remote)
        let merged = HealthItem.merged(local: mine, remote: theirs)
        if merged == mine { return .keepLocal }
        if merged == theirs { return .keepRemote }
        return .keepMerged(SealedObject(id: local.id, kind: .healthItem, meta: try seal(merged, id: local.id), body: nil))
    }

    /// Proves the object opens under this device's key as a Health item with its own ID.
    @discardableResult
    private func check(_ object: SealedObject) throws -> HealthItem {
        guard object.kind == .healthItem else { throw CryptoError.authenticationFailed }
        do {
            return try open(object.meta, id: object.id)
        } catch HealthVaultError.mismatched {
            throw CryptoError.authenticationFailed
        }
    }
}

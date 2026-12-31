import Foundation
import TotalityCore

extension ReadingPlaces: MergedRecord {}

/// Where the person stopped in each Reader file, kept on this device and synced as one sealed record.
///
/// A new place is held here first and sent into the synced record only once the oldest held one has waited
/// `hold`, or as the app goes to the background. So the server sees the record change now and then while
/// the app is in use, which it already sees from background refresh, and never when any one file was
/// opened. The held places are sealed too, and this device reads them straight away.
public actor ReadingPlaceBook {
    static let localSuffix = ".places.local"
    private let local: SealedRecordStore<ReadingPlaces>
    static let syncedSuffix = ".places"
    static let heldSuffix = ".places.held"
    /// How long a new place waits before it goes into the synced record.
    static let hold: TimeInterval = 5 * 60

    private let synced: SealedRecordStore<ReadingPlaces>
    private let held: SealedRecordStore<ReadingPlaces>
    private let now: @Sendable () -> Date
    private let marking: ReaderMarkStore
    /// Read by the group updates extension.
    let origins: GroupOriginStore
    private var heldSince: Date?
    private var pending: SealedRecordStore<ReadingPlaces>.Pending?

    public init(store: any BlobStore, rootKey: ContentRootKey, now: @escaping @Sendable () -> Date = Date.init) {
        // The labels give the records' IDs with the key. Never change them.
        local = SealedRecordStore(store: store, rootKey: rootKey, kind: .readerPlaces, label: "reader-places-local", suffix: Self.localSuffix, purpose: .readerPlaces)
        synced = SealedRecordStore(store: store, rootKey: rootKey, kind: .readerPlaces, label: "reader-places", suffix: Self.syncedSuffix, purpose: .readerPlaces)
        held = SealedRecordStore(store: store, rootKey: rootKey, kind: .readerPlaces, label: "reader-places-held", suffix: Self.heldSuffix, purpose: .readerPlaces)
        marking = ReaderMarkStore(store: store, rootKey: rootKey)
        origins = GroupOriginStore(store: store, rootKey: rootKey)
        self.now = now
    }

    // MARK: Marks and file passwords

    public func marks(of item: UUID) throws -> ReaderMarks { try marking.load(item) }

    /// One change, read and written in one step so two changes on this device can't drop each other.
    @discardableResult
    public func changeMarks(of item: UUID, _ change: @Sendable (inout ReaderMarks) -> Void) throws -> ReaderMarks {
        var marks = try marking.load(item)
        let before = marks
        change(&marks)
        if marks != before { try marking.write(marks) }
        return marks
    }

    /// Read each sealed record once, including the copy that stays on this phone.
    private func records() -> (device: ReadingPlaces, merged: ReadingPlaces) {
        let shared = (try? synced.load()) ?? ReadingPlaces()
        let waiting = (try? held.load()) ?? ReadingPlaces()
        let device = ReadingPlaces.merged((try? local.load()) ?? ReadingPlaces(), waiting)
        return (device, ReadingPlaces.merged(shared, device))
    }

    func all() -> ReadingPlaces { records().merged }

    func positions(_ id: UUID) -> (here: ReadingPlace?, offer: ReadingPlace?) {
        let (device, merged) = records()
        let saved = device.places[id].flatMap { place in
            (merged.removed[id] ?? .distantPast) < place.at ? place : nil
        }
        guard let far = merged.places[id] else { return (saved, nil) }
        if let saved, far.ahead(of: saved) != true { return (saved, nil) }
        return (saved, far)
    }

    func here(_ id: UUID) -> ReadingPlace? { positions(id).here }
    func offered(_ id: UUID) -> ReadingPlace? { positions(id).offer }

    /// PDFKit suppresses page notifications while restoring. Save Go explicitly
    /// so closing immediately or rounding to a nearby reflowed page cannot undo it.
    func accept(_ offer: ReadingPlace, for id: UUID) throws {
        guard offered(id) == offer else { return }
        var device = try local.load() ?? ReadingPlaces()
        device.places[id] = offer
        device.removed[id] = nil
        try local.write(device)
    }

    func place(of id: UUID) -> ReadingPlace? {
        all().places[id]
    }

    func remember(_ spot: ReadingPlace.Spot, listen: Int?, for id: UUID) throws {
        try remember(spot, listen: listen, anchor: nil, for: id)
    }

    func remember(_ spot: ReadingPlace.Spot, listen: Int?, anchor: ReadingAnchor?, spineIndex: Int? = nil, for id: UUID) throws {
        var places = (try? held.load()) ?? ReadingPlaces()
        if let kept = places.places[id], kept.spot == spot, kept.listen == listen, kept.anchor == anchor { return }
        var next = ReadingPlace(spot: spot, listen: listen, at: now(), anchor: anchor)
        next.spineIndex = spineIndex
        switch spot {
        case .book, .pdf:
            var device = try local.load() ?? ReadingPlaces()
            if let previous = device.places[id], previous.ahead(of: next) == true { return }
            device.set(next, for: id)
            try local.write(device)
        case .doc: break
        }
        places.set(next, for: id)
        try held.write(places)
        if heldSince == nil { heldSince = now() }
        try publish(force: false)
    }

    /// Upgrades a legacy checkpoint with a passage anchor in the local held store without changing its timestamp.
    @discardableResult
    func migrate(_ id: UUID, text: String) throws -> ReadingPlace? {
        guard let current = place(of: id), current.anchor == nil else { return place(of: id) }
        let upgraded = current.migrated(for: text)
        guard upgraded.anchor != nil else { return current }
        var waiting = (try? held.load()) ?? ReadingPlaces()
        waiting.set(upgraded, for: id)
        try held.write(waiting)
        if heldSince == nil { heldSince = now() }
        return upgraded
    }

    /// Sends held places into the synced record: as the app goes to the background, or once they've waited.
    public func publish(force: Bool = true) throws {
        guard let waiting = try held.load(), !waiting.places.isEmpty || !waiting.removed.isEmpty else {
            heldSince = nil
            return
        }
        // A held place left from before the app last quit counts as having waited.
        let since = heldSince ?? .distantPast
        guard force || now().timeIntervalSince(since) >= Self.hold else { return }
        let merged = ReadingPlaces.merged((try synced.load()) ?? ReadingPlaces(), waiting)
        try synced.write(merged)
        try held.write(ReadingPlaces())
        heldSince = nil
    }

    /// Drops the places of items deleted for good, here and, at the next send, everywhere.
    func forget(_ ids: Set<UUID>) throws {
        guard !ids.isEmpty else { return }
        for id in ids {
            let marks = try marking.load(id)
            if !marks.versions.isEmpty || marks.password != nil { try changeMarks(of: id) { $0.wipe() } }
        }
        var waiting = (try? held.load()) ?? ReadingPlaces()
        var device = try local.load() ?? ReadingPlaces()
        for id in ids { device.places[id] = nil }
        try local.write(device)
        let date = now()
        for id in ids { waiting.removed[id] = max(waiting.removed[id] ?? date, date) }
        try held.write(waiting.normalized())
        if heldSince == nil { heldSince = date }
    }
}

/// The synced record, as sync reaches it. The held places never leave the device.
extension ReadingPlaceBook: SyncArea {
    public nonisolated var kinds: Set<ContentKind> { [.readerPlaces] }

    public func sealedObjectIDs() throws -> [UUID] { try synced.ids() + marking.ids() + origins.ids() }

    public func sealedHash(of id: UUID) throws -> String? { try sealedObject(id)?.hash }

    public func sealedObject(_ id: UUID) throws -> SealedObject? {
        try marking.object(id) ?? origins.object(id) ?? synced.object(id)
    }

    public func verifiedObject(_ id: UUID) throws -> SealedObject? {
        if let origin = try origins.object(id) {
            _ = try origins.open(origin.meta, id: id)
            return origin
        }
        guard let object = try marking.object(id) else { return try synced.verified(id) }
        _ = try marking.open(object.meta, id: id)
        return object
    }

    public func store(_ object: SealedObject, ifLocalHash expected: String?) throws {
        // Only the key says which of the two a new record is.
        if try marking.has(object.id) || (try? marking.open(object.meta, id: object.id)) != nil {
            guard object.kind == .readerPlaces else { throw CryptoError.authenticationFailed }
            try marking.take(object, ifLocalHash: expected)
        } else if try origins.has(object.id) || (try? origins.open(object.meta, id: object.id)) != nil {
            guard object.kind == .readerPlaces else { throw CryptoError.authenticationFailed }
            try origins.take(object, ifLocalHash: expected)
        } else {
            try synced.take(object, ifLocalHash: expected, pending: &pending)
        }
    }

    /// A server's word that the record was deleted can't be proved, and nothing here deletes it, so it stays.
    public func removeObject(_ id: UUID, ifLocalHash expected: String) throws {}

    public func deletedObjectIDs() throws -> Set<UUID> { [] }

    public func clearDeletion(_ id: UUID) throws {}

    /// The newest place for each item from either side.
    public func resolveConflict(local: SealedObject, remote: SealedObject) throws -> ConflictResolution {
        // A marks record is merged as it's taken, so nothing has to be remembered here.
        if try marking.has(local.id) || origins.has(local.id) { return .keepRemote }
        pending = try synced.conflict(local: local, remote: remote)
        return .keepRemote
    }

    public func emptyOldTrash() throws {}
}

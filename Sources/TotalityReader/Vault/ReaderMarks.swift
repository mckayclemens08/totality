import Foundation
import TotalityCore

/// A place on a PDF page, in the page's own unrotated points, so a turned page keeps its marks.
public struct MarkRect: Codable, Equatable, Sendable {
    public var x, y, width, height: Double
    public init(_ rect: CGRect) {
        x = rect.minX
        y = rect.minY
        width = rect.width
        height = rect.height
    }
    public var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

public struct PageSpot: Codable, Equatable, Sendable {
    public var page: Int
    public var rects: [MarkRect]
    public init(page: Int, rects: [MarkRect]) {
        self.page = page
        self.rects = rects
    }
}

/// One mark a person made on a file. It is kept apart from the file, which never changes.
public struct ReaderMark: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case highlight, underline }
    public enum Color: String, Codable, Sendable, CaseIterable { case yellow, blue, pink, green, red, purple }

    public var id: UUID
    public var kind: Kind
    public var color: Color
    public var spots: [PageSpot]
    public var passage: String
    public var made: Date

    public init(id: UUID = UUID(), kind: Kind, color: Color = .yellow, spots: [PageSpot], passage: String, made: Date = Date()) {
        self.id = id
        self.kind = kind
        self.color = color
        self.spots = spots
        self.passage = passage
        self.made = made
    }
}

/// Everything kept sealed beside one file: its marks, and the password that opened it.
///
/// Every change to a mark is a new version that names the ones it replaces. Two devices changing the same
/// mark without seeing each other leave two versions, and both stay.
public struct ReaderMarks: Codable, Equatable, Sendable, MergedRecord, CustomStringConvertible {
    public struct Version: Codable, Equatable, Sendable {
        public var revision: UUID
        public var mark: ReaderMark
        public var erased: Bool
        public var replaced: Set<UUID>
    }

    public var item: UUID
    public private(set) var versions: [Version] = []
    /// Only ever this file's. Not an account password, and it unlocks nothing else.
    public private(set) var password: String?
    private var passwordAt: Date?
    /// Set when the file is deleted for good. Nothing comes back after it.
    public private(set) var isGone = false

    public init(item: UUID) {
        self.item = item
    }

    /// A password must never reach a log by printing the record.
    public var description: String { "ReaderMarks(\(versions.count) versions)" }

    /// The marks to show, oldest first.
    public var shown: [Version] {
        versions.filter { !$0.erased }.sorted { ($0.mark.made, $0.revision.uuidString) < ($1.mark.made, $1.revision.uuidString) }
    }

    @discardableResult
    public mutating func add(_ mark: ReaderMark) -> UUID {
        let version = Version(revision: UUID(), mark: mark, erased: false, replaced: [])
        versions = Self.combined(versions, [version])
        return version.revision
    }

    /// Changes or erases one version, leaving any other version of the same mark alone.
    @discardableResult
    public mutating func replace(_ revision: UUID, with mark: ReaderMark? = nil, erased: Bool = false) -> UUID? {
        guard let old = versions.first(where: { $0.revision == revision }) else { return nil }
        let version = Version(
            revision: UUID(), mark: mark ?? old.mark, erased: erased, replaced: old.replaced.union([revision]))
        versions = Self.combined(versions, [version])
        return version.revision
    }

    public mutating func keep(password: String, at date: Date = Date()) {
        guard !isGone else { return }
        self.password = password
        passwordAt = date
    }

    public mutating func wipe() {
        versions = []
        password = nil
        passwordAt = nil
        isGone = true
    }

    private static func combined(_ one: [Version], _ other: [Version]) -> [Version] {
        let all = one + other
        let replaced = all.reduce(into: Set<UUID>()) { $0.formUnion($1.replaced) }
        var seen = Set<UUID>()
        return all.filter { !replaced.contains($0.revision) && seen.insert($0.revision).inserted }
            .sorted { $0.revision.uuidString < $1.revision.uuidString }
    }

    public static func merged(_ one: Self, _ other: Self) -> Self {
        var result = one
        if one.isGone || other.isGone {
            result.wipe()
            return result
        }
        result.versions = combined(one.versions, other.versions)
        if let theirs = other.password,
           (other.passwordAt ?? .distantPast, theirs) > (one.passwordAt ?? .distantPast, one.password ?? "") {
            result.password = theirs
            result.passwordAt = other.passwordAt
        }
        return result
    }
}

/// The marks records, one sealed blob for each marked file, under their own key purpose. They sync as rows
/// of the reading places' kind, which today's server already holds; only the key tells them apart.
struct ReaderMarkStore: Sendable {
    static let suffix = ".marks"

    let store: any BlobStore
    let rootKey: ContentRootKey

    private func name(_ id: UUID) -> String { id.uuidString.lowercased() + Self.suffix }

    func ids() throws -> [UUID] {
        try store.names().filter { $0.hasSuffix(Self.suffix) }.compactMap {
            UUID(uuidString: String($0.dropLast(Self.suffix.count)))
        }
    }

    func has(_ id: UUID) throws -> Bool { try store.read(name(id)) != nil }

    func open(_ sealed: Data, id: UUID) throws -> ReaderMarks {
        let key = rootKey.objectKey(for: id, purpose: .readerMarks)
        return try JSONDecoder().decode(ReaderMarks.self, from: ContentCipher.open(sealed, key: key, objectID: id))
    }

    private func seal(_ marks: ReaderMarks, id: UUID) throws -> Data {
        try ContentCipher.seal(JSONEncoder().encode(marks), key: rootKey.objectKey(for: id, purpose: .readerMarks), objectID: id)
    }

    /// Every copy for the file is read, since a key change can leave a second one.
    func load(_ item: UUID) throws -> ReaderMarks {
        var result = ReaderMarks(item: item)
        for id in try ids() {
            guard let data = try store.read(name(id)), let marks = try? open(data, id: id), marks.item == item else { continue }
            result = ReaderMarks.merged(result, marks)
        }
        return result
    }

    func write(_ marks: ReaderMarks) throws {
        let id = rootKey.derivedID(from: "reader-marks/\(marks.item.uuidString.lowercased())")
        // Never write over a record that can't be read.
        if let data = try store.read(name(id)) { _ = try open(data, id: id) }
        try store.write(try seal(marks, id: id), as: name(id))
    }

    func object(_ id: UUID) throws -> SealedObject? {
        try store.read(name(id)).map { SealedObject(id: id, kind: .readerPlaces, meta: $0, body: nil) }
    }

    /// A copy from the server is merged into this device's, never written over it.
    func take(_ object: SealedObject, ifLocalHash expected: String?) throws {
        guard try self.object(object.id)?.hash == expected else { throw SyncError.changedLocally }
        let incoming = try open(object.meta, id: object.id)
        guard let data = try store.read(name(object.id)) else { return try store.write(object.meta, as: name(object.id)) }
        let merged = ReaderMarks.merged(try open(data, id: object.id), incoming)
        try store.write(merged == incoming ? object.meta : try seal(merged, id: object.id), as: name(object.id))
    }
}

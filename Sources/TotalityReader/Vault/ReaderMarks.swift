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

/// A place in a doc or a book, held to the words themselves, so a new font or an edit nearby doesn't move it.
public struct TextAnchor: Codable, Equatable, Sendable {
    public var quote, before, after: String
    public var start: Int

    static let context = 32

    /// `range` is in UTF-16 units of `text`.
    public init?(_ range: NSRange, in text: String) {
        let whole = text as NSString
        guard range.location >= 0, range.length > 0, NSMaxRange(range) <= whole.length else { return nil }
        let exact = whole.rangeOfComposedCharacterSequences(for: range)
        quote = whole.substring(with: exact)
        let from = max(0, exact.location - Self.context)
        before = whole.substring(with: NSRange(location: from, length: exact.location - from))
        let end = NSMaxRange(exact)
        after = whole.substring(with: NSRange(location: end, length: min(Self.context, whole.length - end)))
        start = exact.location
    }

    /// Where the words are now, or nil when they're gone.
    public func locate(in text: String) -> NSRange? {
        let whole = text as NSString
        var best: (range: NSRange, score: Int)?
        var from = 0
        while from < whole.length {
            let found = whole.range(of: quote, options: .literal, range: NSRange(location: from, length: whole.length - from))
            guard found.location != NSNotFound else { break }
            let lead = whole.substring(to: found.location).utf16.suffix(Self.context)
            let tail = whole.substring(from: NSMaxRange(found)).utf16.prefix(Self.context)
            let score = zip(lead.reversed(), before.utf16.reversed()).prefix { $0 == $1 }.count
                + zip(tail, after.utf16).prefix { $0 == $1 }.count
            if best.map({ (score, -abs(found.location - start)) > ($0.score, -abs($0.range.location - start)) }) ?? true {
                best = (found, score)
            }
            from = found.location + 1
        }
        // A few letters turning up somewhere else aren't the marked words.
        guard let best, quote.utf16.count >= 12 || best.score >= 4 || (before.isEmpty && after.isEmpty) else { return nil }
        return best.range
    }
}

/// One line drawn on a page, in the page's own unrotated points.
public struct InkStroke: Codable, Equatable, Sendable {
    public var points: [CGPoint]
    public var width: Double
    public init(points: [CGPoint], width: Double) {
        self.points = points
        self.width = width
    }

    public static let thin = 2.0, thick = 6.0

    public var bounds: CGRect {
        guard let first = points.first else { return .null }
        let box = points.dropFirst().reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
        return box.insetBy(dx: -width, dy: -width)
    }
}

/// One mark a person made on a file. It is kept apart from the file, which never changes.
public struct ReaderMark: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case highlight, underline, ink, text, comment }
    public enum Color: String, Codable, Sendable, CaseIterable { case yellow, blue, pink, green, red, purple }

    public var id: UUID
    public var kind: Kind
    public var color: Color
    public var spots: [PageSpot]
    public var passage: String
    public var made: Date
    /// A drawing's line.
    public var stroke: InkStroke?
    /// Typed words: a note's body, or text put on a page.
    public var body: String?
    /// The comment a reply answers.
    public var parent: UUID?
    /// Where the mark is in a doc or a book, which has no fixed pages.
    public var anchor: TextAnchor?

    public init(
        id: UUID = UUID(), kind: Kind, color: Color = .yellow, spots: [PageSpot], passage: String, made: Date = Date(),
        stroke: InkStroke? = nil, body: String? = nil, parent: UUID? = nil, anchor: TextAnchor? = nil
    ) {
        self.id = id
        self.kind = kind
        self.color = color
        self.spots = spots
        self.passage = passage
        self.made = made
        self.stroke = stroke
        self.body = body
        self.parent = parent
        self.anchor = anchor
    }

    public static func ink(_ stroke: InkStroke, on page: Int, color: Color) -> ReaderMark {
        ReaderMark(kind: .ink, color: color, spots: [PageSpot(page: page, rects: [MarkRect(stroke.bounds)])], passage: "", stroke: stroke)
    }

    public static func typed(_ words: String, at rect: CGRect, on page: Int, color: Color) -> ReaderMark {
        ReaderMark(kind: .text, color: color, spots: [PageSpot(page: page, rects: [MarkRect(rect)])], passage: "", body: words)
    }
}

/// Any JSON, kept as it came.
indirect enum KeptJSON: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case list([KeptJSON])
    case object([String: KeptJSON])

    init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let found = try? value.decode(Bool.self) { self = .bool(found) }
        else if let found = try? value.decode(Double.self) { self = .number(found) }
        else if let found = try? value.decode(String.self) { self = .string(found) }
        else if let found = try? value.decode([KeptJSON].self) { self = .list(found) }
        else { self = .object(try value.decode([String: KeptJSON].self)) }
    }

    func encode(to encoder: any Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .null: try value.encodeNil()
        case .bool(let found): try value.encode(found)
        case .number(let found): try value.encode(found)
        case .string(let found): try value.encode(found)
        case .list(let found): try value.encode(found)
        case .object(let found): try value.encode(found)
        }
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

    /// A version a newer app made, of a kind this one can't show. It's carried along untouched.
    struct Unread: Equatable, Sendable {
        let revision: UUID
        let replaced: Set<UUID>
        let raw: KeptJSON
    }

    private enum Either: Codable {
        case read(Version)
        case unread(Unread)

        private struct Head: Decodable {
            let revision: UUID
            let replaced: Set<UUID>
        }

        init(from decoder: any Decoder) throws {
            if let version = try? Version(from: decoder) {
                self = .read(version)
            } else {
                let head = try Head(from: decoder)
                self = .unread(Unread(revision: head.revision, replaced: head.replaced, raw: try KeptJSON(from: decoder)))
            }
        }

        func encode(to encoder: any Encoder) throws {
            switch self {
            case .read(let version): try version.encode(to: encoder)
            case .unread(let unread): try unread.raw.encode(to: encoder)
            }
        }
    }

    private enum CodingKeys: String, CodingKey { case item, versions, password, passwordAt, isGone }

    public var item: UUID
    public private(set) var versions: [Version] = []
    private(set) var unread: [Unread] = []
    /// Only ever this file's. Not an account password, and it unlocks nothing else.
    public private(set) var password: String?
    private var passwordAt: Date?
    /// Set when the file is deleted for good. Nothing comes back after it.
    public private(set) var isGone = false

    public init(item: UUID) {
        self.item = item
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        item = try values.decode(UUID.self, forKey: .item)
        for entry in try values.decode([Either].self, forKey: .versions) {
            switch entry {
            case .read(let version): versions.append(version)
            case .unread(let other): unread.append(other)
            }
        }
        password = try values.decodeIfPresent(String.self, forKey: .password)
        passwordAt = try values.decodeIfPresent(Date.self, forKey: .passwordAt)
        isGone = try values.decode(Bool.self, forKey: .isGone)
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(item, forKey: .item)
        try values.encode(versions.map(Either.read) + unread.map(Either.unread), forKey: .versions)
        try values.encodeIfPresent(password, forKey: .password)
        try values.encodeIfPresent(passwordAt, forKey: .passwordAt)
        try values.encode(isGone, forKey: .isGone)
    }

    /// A password must never reach a log by printing the record.
    public var description: String { "ReaderMarks(\(versions.count) versions)" }

    /// The marks to show, oldest first.
    public var shown: [Version] {
        versions.filter { !$0.erased }.sorted { ($0.mark.made, $0.revision.uuidString) < ($1.mark.made, $1.revision.uuidString) }
    }

    @discardableResult
    public mutating func add(_ mark: ReaderMark, as revision: UUID = UUID()) -> UUID {
        let version = Version(revision: revision, mark: mark, erased: false, replaced: [])
        versions = Self.combined(versions + [version], unread)
        return version.revision
    }

    /// Changes, erases or brings back one version, leaving any other version of the same mark alone.
    @discardableResult
    public mutating func replace(_ revision: UUID, with mark: ReaderMark? = nil, erased: Bool = false, as new: UUID = UUID()) -> UUID? {
        guard let old = versions.first(where: { $0.revision == revision }) else { return nil }
        let version = Version(revision: new, mark: mark ?? old.mark, erased: erased, replaced: old.replaced.union([revision]))
        versions = Self.combined(versions + [version], unread)
        return version.revision
    }

    public mutating func keep(password: String, at date: Date = Date()) {
        guard !isGone else { return }
        self.password = password
        passwordAt = date
    }

    public mutating func wipe() {
        versions = []
        unread = []
        password = nil
        passwordAt = nil
        isGone = true
    }

    private static func combined(_ all: [Version], _ unread: [Unread]) -> [Version] {
        let replaced = replaced(all, unread)
        var seen = Set<UUID>()
        return all.filter { !replaced.contains($0.revision) && seen.insert($0.revision).inserted }
            .sorted { $0.revision.uuidString < $1.revision.uuidString }
    }

    private static func replaced(_ versions: [Version], _ unread: [Unread]) -> Set<UUID> {
        unread.reduce(into: versions.reduce(into: Set<UUID>()) { $0.formUnion($1.replaced) }) { $0.formUnion($1.replaced) }
    }

    public static func merged(_ one: Self, _ other: Self) -> Self {
        var result = one
        if one.isGone || other.isGone {
            result.wipe()
            return result
        }
        let versions = one.versions + other.versions, others = one.unread + other.unread
        let replaced = replaced(versions, others)
        var seen = Set<UUID>()
        result.unread = others.filter { !replaced.contains($0.revision) && seen.insert($0.revision).inserted }
            .sorted { $0.revision.uuidString < $1.revision.uuidString }
        result.versions = combined(versions, others)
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

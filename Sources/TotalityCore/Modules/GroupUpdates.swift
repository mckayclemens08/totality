import Foundation

/// One state a group's file has been in: who put it there, when, and the sealed file it was.
public struct GroupFileVersion: Equatable, Sendable, Identifiable {
    public let attachment: GroupDocAttachment
    public let author: String
    public let date: Date
    /// The post that put it there: a restored file is a version of its own.
    public let id: String

    /// How long an older version can still be restored after a newer one took its place.
    public static let kept: TimeInterval = 30 * 24 * 60 * 60

    public init(attachment: GroupDocAttachment, author: String, date: Date, id: String? = nil) {
        self.id = id ?? "\(attachment.id.uuidString)@\(date.timeIntervalSince1970)"
        self.attachment = attachment
        self.author = author
        self.date = date
    }

    /// Newest first: the current one, then those replaced within the last 30 days.
    public static func offered(_ oldestFirst: [GroupFileVersion], now: Date) -> [GroupFileVersion] {
        oldestFirst.indices.reversed().filter { index in
            index == oldestFirst.count - 1 || now.timeIntervalSince(oldestFirst[index + 1].date) <= kept
        }.map { oldestFirst[$0] }
    }

    /// The older version a comment was written on, or nil when it's on the current one.
    public static func version(of comment: Date, in oldestFirst: [GroupFileVersion]) -> GroupFileVersion? {
        guard let current = oldestFirst.last, comment < current.date else { return nil }
        return oldestFirst.last { $0.date <= comment } ?? oldestFirst.first
    }
}

/// Where the files of one group doc came from. Private to the person who added them: sealed with their own content
/// key and synced only to their devices. None of it is ever posted in a group's room.
public struct GroupOrigin: MergedRecord {
    public struct File: Codable, Equatable, Sendable {
        /// The Reader item or Drive file.
        public var item: UUID
        /// What it was when last sent: a cheap mark (date and size, or Drive's modified time)...
        public var stamp: String
        /// ...and the hash of its contents, so a touched but unchanged file isn't called newer. Nil for Drive.
        public var hash: String?
        /// The sealed files this person has put here. Any other one there now is someone else's.
        public var sent: Set<UUID>
        public var isDrive: Bool
        public var at: Date

        public init(item: UUID, stamp: String, hash: String?, sent: Set<UUID>, isDrive: Bool = false, at: Date) {
            self.item = item
            self.stamp = stamp
            self.hash = hash
            self.sent = sent
            self.isDrive = isDrive
            self.at = at
        }
    }

    /// The group doc's room.
    public let doc: String
    /// The Reader folder a folder's doc came from.
    public var folder: ReaderPlace?
    /// By the file's place in the doc, which stays the same when its contents are replaced.
    public var files: [UUID: File]

    public init(doc: String, folder: ReaderPlace? = nil, files: [UUID: File] = [:]) {
        self.doc = doc
        self.folder = folder
        self.files = files
    }

    /// The later word on each file wins, and everything either device sent is remembered.
    public static func merged(_ one: GroupOrigin, _ other: GroupOrigin) -> GroupOrigin {
        var result = one
        result.folder = [one.folder, other.folder].compactMap { $0 }.min { $0.id.uuidString < $1.id.uuidString }
        for (id, theirs) in other.files {
            guard let ours = result.files[id] else { result.files[id] = theirs; continue }
            var later = (theirs.at, theirs.stamp) > (ours.at, ours.stamp) ? theirs : ours
            later.sent = ours.sent.union(theirs.sent)
            result.files[id] = later
        }
        return result
    }
}

/// How the Reader's originals differ from what a group doc has.
public struct GroupUpdatePlan: Equatable, Sendable {
    /// What an original is now.
    public struct Current: Equatable, Sendable {
        public let item: UUID
        public let stamp: String
        public init(item: UUID, stamp: String) {
            self.item = item
            self.stamp = stamp
        }
    }

    /// Files in the doc whose original's mark differs. Its contents still say whether it really changed.
    public var touched: [UUID] = []
    /// Originals the doc has no file for.
    public var new: [UUID] = []
    /// Files in the doc whose original is no longer there.
    public var gone: [UUID] = []

    public init(origin: GroupOrigin, inDoc: Set<UUID>, originals: [Current]) {
        let byItem = Dictionary(originals.map { ($0.item, $0) }, uniquingKeysWith: { first, _ in first })
        for (file, from) in origin.files where inDoc.contains(file) {
            guard let now = byItem[from.item] else { gone.append(file); continue }
            if now.stamp != from.stamp { touched.append(file) }
        }
        // One taken out of the group stays out: it isn't offered again as new.
        let known = Set(origin.files.values.map(\.item))
        new = originals.map(\.item).filter { !known.contains($0) }
        touched.sort { $0.uuidString < $1.uuidString }
        gone.sort { $0.uuidString < $1.uuidString }
    }
}

/// Keeps where group docs' files came from, on the person's side only.
public protocol GroupOriginKeeping: Sendable {
    func groupOrigin(_ doc: String) async -> GroupOrigin?
    func keepGroupOrigin(_ origin: GroupOrigin) async throws
}

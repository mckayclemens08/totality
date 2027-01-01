import Foundation
import SwiftUI

/// Which module backs a group doc room. A string rather than an enum, so a kind added by a newer build reads
/// on an older one as a doc it can't open, and survives being posted again in a snapshot, instead of failing the
/// whole group post.
public struct GroupDocKind: RawRepresentable, Codable, Sendable, Hashable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard !raw.isEmpty, raw.count <= 32, raw.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Bad doc kind"))
        }
        self.init(rawValue: raw)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public static let reader = GroupDocKind(rawValue: "reader")
    public static let list = GroupDocKind(rawValue: "list")
    /// A database with views (TotalityTasks).
    public static let database = GroupDocKind(rawValue: "database")

    /// The kinds this build can make and open.
    public static let allCases: [GroupDocKind] = [.reader, .list, .database]
    public var isKnown: Bool { Self.allCases.contains(self) }

    public var systemImage: String {
        switch self {
        case .reader: "doc.text"
        case .list: "checklist"
        case .database: "tablecells"
        default: "questionmark.square.dashed"
        }
    }

    public var newHeading: String {
        switch self {
        case .reader: "New document"
        case .list: "New list"
        case .database: "New database"
        default: "New"
        }
    }

    public static func fallbackTitle(_ kind: GroupDocKind) -> String {
        switch kind {
        case .reader: "Untitled"
        case .list: "Shared list"
        case .database: "Database"
        default: "Needs a newer Totality"
        }
    }
}

/// Access level for a group doc (group defaults and per-doc grants).
public enum GroupDocAccess: String, Codable, Sendable, Comparable, CaseIterable, Hashable {
    case noAccess
    case view
    case comment
    case edit

    public var powerLevel: Int? {
        switch self {
        case .noAccess: nil
        case .view: 0
        case .comment: 25
        case .edit: 50
        }
    }

    public init?(powerLevel: Int) {
        if powerLevel >= 50 { self = .edit }
        else if powerLevel >= 25 { self = .comment }
        else if powerLevel >= 0 { self = .view }
        else { return nil }
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        let rank: (Self) -> Int = {
            switch $0 {
            case .noAccess: -1
            case .view: 0
            case .comment: 1
            case .edit: 2
            }
        }
        return rank(lhs) < rank(rhs)
    }
}

/// Preview metadata built inside a doc room's encrypted timeline; never stored in the group room.
public struct GroupDocPreview: Equatable, Sendable {
    public let docID: UUID?
    public let title: String
    public let excerpt: String?
    public let itemCount: Int?
    public let ref: ContentRef?
    public let isComplete: Bool
    public let isClosed: Bool
    public let hasUnreadable: Bool
    /// The folders it's in, outermost first. Empty at the top.
    public let folder: [String]

    public init(
        docID: UUID?,
        title: String,
        excerpt: String? = nil,
        itemCount: Int? = nil,
        ref: ContentRef? = nil,
        isComplete: Bool,
        isClosed: Bool,
        hasUnreadable: Bool,
        folder: [String] = []
    ) {
        self.folder = folder
        self.docID = docID
        self.title = title
        self.excerpt = excerpt
        self.itemCount = itemCount
        self.ref = ref
        self.isComplete = isComplete
        self.isClosed = isClosed
        self.hasUnreadable = hasUnreadable
    }
}

/// A comment posted inside a group doc room under `SharedRoomMarker.groupDocComment`.
public struct GroupDocComment: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let targetID: UUID?
    public let author: String
    public let date: Date
    public internal(set) var text: String
    public internal(set) var resolved: Bool?
    /// Who copied it here when the group was handed over. Set only once this device has found the comment it was copied
    /// from; until then `author` is the copier and `date` is when they posted it, as the room says.
    public var copiedBy: String?
    /// The comment the copier says it's a copy of.
    public var origin: Origin?

    public struct Origin: Codable, Equatable, Sendable {
        public let room: String
        public let event: String
        public let author: String
        public let date: Date

        public init(room: String, event: String, author: String, date: Date) {
            self.room = room
            self.event = event
            self.author = author
            self.date = date
        }
    }

    /// This comment as `real`'s writer's, if it says just what that one does. Otherwise unchanged.
    public func vouched(by real: GroupDocComment) -> GroupDocComment {
        guard let origin, real.id == origin.event, real.author.lowercased() == origin.author.lowercased(),
              abs(real.date.timeIntervalSince(origin.date)) < 1, real.text == text, real.targetID == targetID else { return self }
        // Copied by themselves: theirs either way.
        return GroupDocComment(id: id, targetID: targetID, author: real.author, date: real.date, text: text, copiedBy: author, origin: origin, resolved: resolved)
    }

    public init(id: String, targetID: UUID? = nil, author: String, date: Date, text: String, copiedBy: String? = nil, origin: Origin? = nil, resolved: Bool? = nil) {
        self.resolved = resolved
        self.id = id
        self.targetID = targetID
        self.author = author
        self.date = date
        self.text = text
        self.copiedBy = copiedBy
        self.origin = origin
    }
}

/// A comment a group's new owner carries over from the doc's old room. Its own kind, so an app from before
/// handovers leaves it out instead of showing it as something the new owner said. It counts only from the owner.
public struct GroupDocCopiedComment: Codable, Equatable, Sendable {
    public var v = 1
    public var kind = "copiedComment"
    public var targetID: UUID?
    public var author: String
    public var date: Date
    public var text: String
    public var resolved: Bool?
    /// The comment's own room and event, for others to check it against.
    public var room: String?
    public var event: String?

    /// `room` is the one it's copied from now. One copied before still names where it was written.
    public init(_ comment: GroupDocComment, in room: String) {
        let origin = comment.copiedBy == nil ? nil : comment.origin
        targetID = comment.targetID
        author = comment.author
        date = comment.date
        text = comment.text
        resolved = comment.resolved
        self.room = origin?.room ?? room
        event = origin?.event ?? comment.id
    }

    public func encoded() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }

    public static func decode(_ body: String) -> GroupDocCopiedComment? {
        guard body.utf8.count <= 32_768,
              let post = try? JSONDecoder().decode(GroupDocCopiedComment.self, from: Data(body.utf8)),
              post.v == 1, post.kind == "copiedComment", !post.author.isEmpty, post.author.count <= 255,
              !post.author.contains(where: \.isNewline), post.date.timeIntervalSince1970.isFinite,
              !post.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              post.text.count <= GroupDocCommentPost.maxLength else { return nil }
        return post
    }
}

/// Wire payload for comments inside a group doc room (`app.totality.groups.doc.comment`).
public struct GroupDocCommentPost: Codable, Equatable, Sendable {
    public static let maxLength = 4000
    public var v = 1
    public var kind = "comment"
    public var targetID: UUID?
    public var taskID: UUID?
    public var text: String

    public init(targetID: UUID? = nil, text: String) {
        self.targetID = targetID
        self.taskID = targetID
        self.text = text
    }

    public func encoded() throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= Self.maxLength else {
            throw SharedRoomError.failed("Keep comments between 1 and \(Self.maxLength) characters.")
        }
        var copy = self
        copy.text = trimmed
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(copy), as: UTF8.self)
    }

    public static func decode(_ body: String) -> GroupDocCommentPost? {
        guard body.utf8.count <= 32_768,
              let post = try? JSONDecoder().decode(GroupDocCommentPost.self, from: Data(body.utf8)),
              post.v == 1, post.kind == "comment" else { return nil }
        let trimmed = post.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= Self.maxLength else { return nil }
        var normalized = post
        normalized.text = trimmed
        return normalized
    }
}

public typealias GroupDocCommentPoster = @MainActor @Sendable (String) async throws -> Void
public typealias GroupDocEventPoster = @MainActor @Sendable (String) async throws -> Void

/// One file of a doc that is a whole folder.
public struct GroupDocFile: Equatable, Sendable, Identifiable {
    /// Its place in the doc, which stays when it's renamed.
    public let id: UUID
    public let attachment: GroupDocAttachment
    /// Where it goes among the others.
    public let place: Double

    public init(id: UUID, attachment: GroupDocAttachment, place: Double) {
        self.id = id
        self.attachment = attachment
        self.place = place
    }
}

/// Bridge implemented by `TotalityReader` and `TotalityTasks` and registered on `ModuleRegistry`
/// so `TotalityGroups` can host group docs and task lists without importing either module.
public protocol GroupDocHosting: Sendable {
    @MainActor func keepPrivateCopy(title: String, text: String) async -> Bool
    /// Whether the person has highlights or notes of their own on a doc that's about to be copied to a group.
    @MainActor func hasMarks(on doc: UUID) async -> Bool
    var docKind: GroupDocKind { get }

    /// Builds a preview from a validated doc replay (never stored outside the doc room).
    func preview(room: String, replay: GroupDocReplay) -> GroupDocPreview

    /// Produces encrypted payload strings for a full snapshot of the doc or list for late joiners.
    func snapshotPayloads(room: String, replay: GroupDocReplay) throws -> [String]

    /// The same for the doc's new room when its group is handed over. Comments aren't in it: they go separately,
    /// marked as copies.
    func handoverPayloads(room: String, replay: GroupDocReplay) throws -> [String]

    /// Every comment on the doc this phone can read, for the new room.
    func handoverComments(room: String, replay: GroupDocReplay) -> [GroupDocComment]

    /// Produces initial encrypted payload strings when creating a blank doc/list or importing a `ContentRef`.
    func initialPayloads(title: String, from ref: ContentRef?) async throws -> (docID: UUID, payloads: [String])

    /// The first posts of a doc that starts with these words.
    func initialPayloads(title: String, text: String) throws -> (docID: UUID, payloads: [String])

    /// The same with its photos, each sealed under a new key and sent with `store` before any post is made.
    func initialPayloads(
        writing: GroupDocText, store: @escaping @Sendable (Data) async throws -> String
    ) async throws -> (docID: UUID, payloads: [String])

    /// Produces initial encrypted payload strings referencing an encrypted attachment inside the doc.
    func initialPayloads(for attachment: GroupDocAttachment) async throws -> (docID: UUID, payloads: [String])

    /// The files of a doc that is a whole folder, in order, or none once all of them were taken out. Nil for any other doc.
    func files(room: String, replay: GroupDocReplay) -> [GroupDocFile]?

    /// Whether such a doc holds anything besides its files, such as words someone wrote with an older Totality.
    func hasMoreThanFiles(room: String, replay: GroupDocReplay) -> Bool

    /// The first posts of a doc that is a whole folder. `places` says where each file goes.
    func initialPayloads(folder name: String, files: [GroupDocAttachment], places: [Double]) throws -> (docID: UUID, payloads: [String])

    /// Posts that add files to such a doc. The same file posted twice is there once.
    func payloads(adding files: [GroupDocAttachment], places: [Double], to docID: UUID) throws -> [String]

    /// Posts that take files out of such a doc.
    func payloads(removing files: [UUID], room: String, replay: GroupDocReplay) throws -> [String]

    /// The file at a place in the doc, or the doc's one file when no place is named.
    func currentFile(_ place: UUID?, room: String, replay: GroupDocReplay) -> (place: UUID, attachment: GroupDocAttachment)?

    /// The post that changes which file is at a place, and nothing else.
    func payloads(replacing place: UUID, with attachment: GroupDocAttachment, room: String, replay: GroupDocReplay) throws -> [String]

    /// Every file that has been at a place, oldest first.
    func versions(of place: UUID, room: String, replay: GroupDocReplay) -> [GroupFileVersion]

    /// The doc's readable content for a decrypted export, or nil if it can't be read in full.
    func export(room: String, replay: GroupDocReplay) -> GroupDocExport?

    /// The block a synced-block source holds, or nil when the doc isn't one.
    func syncedBlock(room: String, replay: GroupDocReplay) -> SyncedBlockContent?

    /// The first posts of a new synced-block source.
    func initialPayloads(syncedBlock name: String, text: String) throws -> (docID: UUID, payloads: [String])

    /// Posts that change a source's text, or mark it deleted everywhere.
    func syncedBlockEdit(room: String, replay: GroupDocReplay, text: String?, deleted: Bool) throws -> [String]

    /// Source rooms the doc's reference blocks name.
    func referencedSyncedBlocks(room: String, replay: GroupDocReplay) -> [String]

    /// Whether the doc's page brings its own header, as a file open on the Reader's pages does.
    @MainActor
    func fillsPage(room: String, replay: GroupDocReplay) -> Bool

    /// The page for one file of a doc that is a whole folder. `accessLevel` is the doc's.
    @MainActor
    func view(
        file: UUID,
        room: String,
        accessLevel: Int,
        replay: GroupDocReplay,
        postMutation: @escaping GroupDocEventPoster,
        postComment: @escaping GroupDocCommentPoster
    ) -> AnyView

    /// Renders the embedded doc or task-list screen for a room.
    @MainActor
    func view(
        room: String,
        accessLevel: Int,
        replay: GroupDocReplay,
        postMutation: @escaping GroupDocEventPoster,
        postComment: @escaping GroupDocCommentPoster
    ) -> AnyView
}

public extension GroupDocHosting {
    public func initialPayloads(
        writing: GroupDocText, store: @escaping @Sendable (Data) async throws -> String
    ) async throws -> (docID: UUID, payloads: [String]) {
        guard writing.photos.isEmpty else { throw SharedRoomError.failed("Photos can’t be sent here.") }
        return try initialPayloads(title: writing.title, text: writing.text)
    }

    func currentFile(_ place: UUID?, room: String, replay: GroupDocReplay) -> (place: UUID, attachment: GroupDocAttachment)? { nil }
    func payloads(replacing place: UUID, with attachment: GroupDocAttachment, room: String, replay: GroupDocReplay) throws -> [String] {
        throw SharedRoomError.notAllowed
    }
    func versions(of place: UUID, room: String, replay: GroupDocReplay) -> [GroupFileVersion] { [] }

    @MainActor func keepPrivateCopy(title: String, text: String) async -> Bool { false }
    @MainActor func hasMarks(on doc: UUID) async -> Bool { false }
    @MainActor
    func fillsPage(room: String, replay: GroupDocReplay) -> Bool { false }

    func handoverPayloads(room: String, replay: GroupDocReplay) throws -> [String] {
        try snapshotPayloads(room: room, replay: replay)
    }

    func handoverComments(room: String, replay: GroupDocReplay) -> [GroupDocComment] { replay.comments }

    func initialPayloads(for attachment: GroupDocAttachment) async throws -> (docID: UUID, payloads: [String]) {
        try await initialPayloads(title: attachment.filename, from: nil)
    }

    func export(room: String, replay: GroupDocReplay) -> GroupDocExport? { nil }

    func files(room: String, replay: GroupDocReplay) -> [GroupDocFile]? { nil }

    func hasMoreThanFiles(room: String, replay: GroupDocReplay) -> Bool { false }

    func initialPayloads(title: String, text: String) throws -> (docID: UUID, payloads: [String]) {
        throw SharedRoomError.failed("Docs aren’t ready right now.")
    }

    func initialPayloads(folder name: String, files: [GroupDocAttachment], places: [Double]) throws -> (docID: UUID, payloads: [String]) {
        throw SharedRoomError.failed("Folders aren’t ready right now.")
    }

    func payloads(adding files: [GroupDocAttachment], places: [Double], to docID: UUID) throws -> [String] {
        throw SharedRoomError.failed("Folders aren’t ready right now.")
    }

    func payloads(removing files: [UUID], room: String, replay: GroupDocReplay) throws -> [String] {
        throw SharedRoomError.failed("Folders aren’t ready right now.")
    }

    @MainActor
    func view(
        file: UUID, room: String, accessLevel: Int, replay: GroupDocReplay,
        postMutation: @escaping GroupDocEventPoster, postComment: @escaping GroupDocCommentPoster
    ) -> AnyView {
        view(room: room, accessLevel: accessLevel, replay: replay, postMutation: postMutation, postComment: postComment)
    }

    func syncedBlock(room: String, replay: GroupDocReplay) -> SyncedBlockContent? { nil }

    func initialPayloads(syncedBlock name: String, text: String) throws -> (docID: UUID, payloads: [String]) {
        throw SharedRoomError.failed("Synced blocks aren’t ready right now.")
    }

    func syncedBlockEdit(room: String, replay: GroupDocReplay, text: String?, deleted: Bool) throws -> [String] { [] }

    func referencedSyncedBlocks(room: String, replay: GroupDocReplay) -> [String] { [] }
}

/// A doc's readable content for a decrypted export, made on the phone and never sent anywhere by Totality.
public struct GroupDocExport: Sendable, Equatable {
    public let title: String
    /// The file's extension, such as "md".
    public let fileExtension: String
    public let text: String
    /// Files inside the doc, still sealed; the exporter downloads and opens each one.
    public var attachments: [GroupDocAttachment]

    public init(title: String, fileExtension: String, text: String, attachments: [GroupDocAttachment] = []) {
        self.title = title
        self.fileExtension = fileExtension
        self.text = text
        self.attachments = attachments
    }
}

/// Group-level replay wrapper over doc/list room histories.
///
/// Enforces exact numeric power levels (`>= 75` create/bind/close/post-gap snapshot, `>= 50` edit/snapshot,
/// `>= 25` comment, `0` nothing), pinned doc-room power-level validation, cut-short history authority,
/// and `docID` binding from the `>= 75` listing before forwarding sanitized history to Reader/Tasks.
public struct GroupDocReplay: Equatable, Sendable {
    public static let voidMessage = "This doc's settings changed outside Totality"

    public let isEncrypted: Bool
    public let isVoided: Bool
    public let voidReason: String?
    public let docID: UUID?
    public let isComplete: Bool
    public let isClosed: Bool
    public let hasUnreadable: Bool
    /// Something this device couldn't open hasn't been covered by a whole copy since, so this may be missing
    /// changes others see.
    public let hasUncoveredGap: Bool
    public let refused: Int
    public private(set) var comments: [GroupDocComment]
    public let acceptedEventIDs: Set<String>
    public let sanitizedHistory: SharedRoomHistory

    /// The same with comments a module has checked against the ones they were copied from.
    public func showing(_ comments: [GroupDocComment]) -> Self {
        var replay = self
        replay.comments = comments
        return replay
    }

    private struct Envelope: Decodable {
        struct ListHeader: Decodable { var id: UUID }
        var v: Int?
        var kind: String?
        var docID: UUID?
        var list: ListHeader?
        var task: ListTaskHeader?
        var copy: CopyPart?

        struct ListTaskHeader: Decodable {
            var listID: UUID?
        }
    }

    public static func replay(
        _ history: SharedRoomHistory,
        expectedDocID: UUID? = nil,
        owner: String? = nil,
        validatePowerSettings customPowerSettings: (([RoomPowerSettings]) -> Bool)? = nil,
        validateRoles customRoles: (([String: Int], _ isCurrent: Bool) -> Bool)? = nil
    ) -> GroupDocReplay {
        // Defaults can't see `owner` as default arguments, so they're built here.
        let validatePowerSettings = customPowerSettings ?? { settings in
            settings.allSatisfy { isPinned($0, owner: owner) }
        }
        let validateRoles = customRoles ?? { levels, _ in
            levels.allSatisfy { user, level in
                if let owner, user.lowercased() == owner.lowercased() { return true }
                return level <= 75
            }
        }
        guard history.isEncrypted else {
            return GroupDocReplay(
                isEncrypted: false, isVoided: false, voidReason: nil, docID: expectedDocID,
                isComplete: false, isClosed: false, hasUnreadable: false, hasUncoveredGap: false, refused: 0,
                comments: [], acceptedEventIDs: [],
                sanitizedHistory: SharedRoomHistory(events: [], members: [], isEncrypted: false)
            )
        }

        if history.touchedPinnedState || !validatePowerSettings(history.powerSettingsHistory) {
            return voided(docID: expectedDocID, members: history.members)
        }

        // Validate every real `.roles` event in history as well as current members.
        for (index, event) in history.events.enumerated() {
            if case .roles(let levels) = event {
                let syntheticOpening = index == 0 && (history.openingCreators != nil || !history.reachedStart)
                if !syntheticOpening && !validateRoles(levels, false) {
                    return voided(docID: expectedDocID, members: history.members)
                }
            }
        }
        let currentLevels = Dictionary(history.members.map { ($0.username, $0.level) }, uniquingKeysWith: max)
        if !history.members.isEmpty && !validateRoles(currentLevels, true) {
            return voided(docID: expectedDocID, members: history.members)
        }

        var levels: [String: Int] = [:]
        var hasUncoveredGap = !history.reachedStart
        var hasUnreadable = false
        var copies = CopyTracker()
        // Between the parts of a copy that closes a gap, others' changes count: the copy was made before them.
        var isCopying = false
        var docID = expectedDocID
        var isComplete = false
        var isClosed = false
        var refused = 0
        var comments: [GroupDocComment] = []
        var accepted = Set<String>()
        var sanitizedEvents: [SharedRoomEvent] = []
        var deletedComments = Set<String>()

        func level(of sender: String) -> Int? {
            levels[sender] ?? levels.first(where: { $0.key.lowercased() == sender.lowercased() })?.value
        }

        // Written while this phone was missing some of the doc. They're shown once a copy makes up for that, since only
        // then is it sure the doc wasn't closed before them.
        var held: [(comment: GroupDocComment, event: SharedRoomEvent)] = []
        func showHeldComments() {
            for (comment, event) in held {
                comments.append(comment)
                accepted.insert(comment.id)
                sanitizedEvents.append(event)
            }
            held = []
        }

        for (index, event) in history.events.enumerated() {
            switch event {
            case .roles(let now):
                if index == 0 {
                    if let openingCreators = history.openingCreators {
                        levels = openingCreators
                    } else if !history.reachedStart {
                        levels = now.filter { $0.value >= 100 }
                    } else {
                        levels = now
                    }
                } else {
                    levels = now
                }
                sanitizedEvents.append(.roles(levels))

            case .unreadable:
                hasUncoveredGap = true
                hasUnreadable = true
                isCopying = false
                copies.sawUnreadable()
                sanitizedEvents.append(event)

            case .post(let eventID, let sender, let date, let body):
                guard !isClosed, let senderLevel = level(of: sender), senderLevel >= 25 else {
                    refused += 1
                    continue
                }
                let msgtype = history.messageTypes[eventID]
                // Highlights and notes on the words. The module that shows them says who may remove one.
                if GroupDocMarkKind.isMark(body) {
                    accepted.insert(eventID)
                    sanitizedEvents.append(event)
                    continue
                }
                if msgtype == SharedRoomMarker.groupDocComment || msgtype == nil,
                   let change = GroupCommentChange.decode(body) {
                    guard !hasUncoveredGap, change.apply(to: &comments, sender: sender, level: senderLevel) else {
                        refused += 1
                        continue
                    }
                    accepted.insert(eventID)
                    if change.action == .delete { deletedComments.insert(change.event) }
                    sanitizedEvents.append(event)
                    continue
                }
                if msgtype == SharedRoomMarker.groupDocComment {
                    guard let comment = GroupDocCommentPost.decode(body) else {
                        refused += 1
                        continue
                    }
                    held.append((GroupDocComment(
                        id: eventID, targetID: comment.targetID ?? comment.taskID,
                        author: sender, date: date, text: comment.text
                    ), event))
                    if !hasUncoveredGap { showHeldComments() }
                    continue
                }

                guard let data = body.data(using: .utf8),
                      let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
                      let kind = envelope.kind else {
                    refused += 1
                    continue
                }

                switch kind {
                case "binding":
                    guard senderLevel >= 75 else { refused += 1; continue }
                    accepted.insert(eventID)

                case "docGrants":
                    // Control events handled at the group-doc layer.
                    guard senderLevel >= 75 else { refused += 1; continue }
                    accepted.insert(eventID)

                case "doc", "list":
                    let payloadID = envelope.docID ?? envelope.list?.id
                    // A doc's room is set up before anyone else is in it, so all a person can't open from before the doc's
                    // own first post is that. From there on they have the whole doc.
                    let isStart = history.reachedStart && !isComplete
                    guard senderLevel >= 75, !hasUncoveredGap || isStart, let payloadID else {
                        refused += 1
                        continue
                    }
                    if let existing = docID {
                        guard payloadID == existing else { refused += 1; continue }
                    } else {
                        docID = payloadID
                    }
                    if hasUncoveredGap {
                        hasUncoveredGap = false
                        hasUnreadable = false
                        sanitizedEvents.removeAll { if case .unreadable = $0 { true } else { false } }
                        showHeldComments()
                    }
                    isComplete = true
                    accepted.insert(eventID)
                    appendElevatedIfNeeded(event, sender: sender, senderLevel: senderLevel, baseLevels: levels, to: &sanitizedEvents)

                case "close", "closeList":
                    guard senderLevel >= 75 else { refused += 1; continue }
                    if let existing = docID, let payloadID = envelope.docID, payloadID != existing {
                        refused += 1
                        continue
                    }
                    isClosed = true
                    accepted.insert(eventID)
                    appendElevatedIfNeeded(event, sender: sender, senderLevel: senderLevel, baseLevels: levels, to: &sanitizedEvents)

                case "snapshot":
                    let requiredLevel = hasUncoveredGap ? 75 : 50
                    guard senderLevel >= requiredLevel,
                          let payloadID = envelope.docID ?? envelope.list?.id else {
                        refused += 1
                        continue
                    }
                    if let existing = docID {
                        guard payloadID == existing else { refused += 1; continue }
                    } else if senderLevel >= 75 {
                        docID = payloadID
                    } else {
                        refused += 1
                        continue
                    }
                    switch copies.take(envelope.copy) {
                    case .whole:
                        hasUncoveredGap = false
                        showHeldComments()
                        isCopying = false
                        isComplete = true
                    case .wholeWithGap:
                        isCopying = false
                        isComplete = true
                    case .partial:
                        isCopying = hasUncoveredGap
                    }
                    accepted.insert(eventID)
                    sanitizedEvents.append(event)

                case "blocks", "title", "task", "removeTask", "dbSchema", "dbRow", "dbRows", "dbRemoveRow", "dbView", "dbRemoveView",
                     "dbForm":
                    let isCopy = envelope.copy != nil
                    guard senderLevel >= (isCopy && hasUncoveredGap ? 75 : 50), !hasUncoveredGap || isCopying || isCopy,
                          let existing = docID else {
                        refused += 1
                        continue
                    }
                    let payloadID = envelope.docID ?? envelope.task?.listID
                    if let payloadID, payloadID != existing {
                        refused += 1
                        continue
                    }
                    if isCopy {
                        switch copies.take(envelope.copy) {
                        case .whole:
                            hasUncoveredGap = false
                            showHeldComments()
                            isCopying = false
                            isComplete = true
                        case .wholeWithGap:
                            isCopying = false
                            isComplete = true
                        case .partial: break
                        }
                    }
                    accepted.insert(eventID)
                    sanitizedEvents.append(event)

                case "dbResponse":
                    // Anyone who can comment can answer a form. The database checks the form is open and
                    // that the response only adds a row.
                    guard !hasUncoveredGap || isCopying, let existing = docID else { refused += 1; continue }
                    if let payloadID = envelope.docID, payloadID != existing { refused += 1; continue }
                    accepted.insert(eventID)
                    sanitizedEvents.append(event)

                case "copiedComment":
                    guard senderLevel >= 100, !hasUncoveredGap, let copy = GroupDocCopiedComment.decode(body) else {
                        refused += 1
                        continue
                    }
                    comments.append(GroupDocComment(
                        id: eventID, targetID: copy.targetID, author: sender, date: date, text: copy.text,
                        origin: copy.room.flatMap { room in
                            copy.event.map { GroupDocComment.Origin(room: room, event: $0, author: copy.author, date: copy.date) }
                        }, resolved: copy.resolved
                    ))
                    accepted.insert(eventID)

                case "askForCopy":
                    guard senderLevel >= 50 else { refused += 1; continue }
                    accepted.insert(eventID)
                    sanitizedEvents.append(event)

                case "comment":
                    guard let comment = GroupDocCommentPost.decode(body) else {
                        refused += 1
                        continue
                    }
                    held.append((GroupDocComment(
                        id: eventID, targetID: comment.targetID ?? comment.taskID,
                        author: sender, date: date, text: comment.text
                    ), event))
                    if !hasUncoveredGap { showHeldComments() }

                default:
                    refused += 1
                }
            }
        }

        refused += held.count
        // List hosts also read the sanitized event stream for legacy comments. A deleted
        // original must not be copied into the next owner's room during handover.
        if !deletedComments.isEmpty {
            sanitizedEvents.removeAll {
                if case .post(let id, _, _, _) = $0 { return deletedComments.contains(id) }
                return false
            }
        }
        var sanitized = SharedRoomHistory(events: sanitizedEvents, members: history.members, isEncrypted: true)
        sanitized.reachedStart = history.reachedStart
        sanitized.messageTypes = history.messageTypes
        sanitized.powerSettingsHistory = history.powerSettingsHistory

        return GroupDocReplay(
            isEncrypted: true, isVoided: false, voidReason: nil, docID: docID,
            isComplete: isComplete, isClosed: isClosed, hasUnreadable: hasUnreadable, hasUncoveredGap: hasUncoveredGap, refused: refused,
            comments: comments, acceptedEventIDs: accepted, sanitizedHistory: sanitized
        )
    }

    private static func appendElevatedIfNeeded(
        _ event: SharedRoomEvent,
        sender: String,
        senderLevel: Int,
        baseLevels: [String: Int],
        to out: inout [SharedRoomEvent]
    ) {
        if senderLevel >= 75 && senderLevel < 100 {
            var elevated = baseLevels
            elevated[sender] = 100
            out.append(.roles(elevated))
            out.append(event)
            out.append(.roles(baseLevels))
        } else {
            out.append(event)
        }
    }

    private static func voided(docID: UUID?, members: [SharedRoomMember]) -> GroupDocReplay {
        GroupDocReplay(
            isEncrypted: true, isVoided: true, voidReason: voidMessage, docID: docID,
            isComplete: false, isClosed: false, hasUnreadable: false, hasUncoveredGap: false, refused: 0,
            comments: [], acceptedEventIDs: [],
            sanitizedHistory: SharedRoomHistory(events: [], members: members, isEncrypted: true)
        )
    }

    public static func isPinned(_ settings: RoomPowerSettings, owner: String?) -> Bool {
        guard settings.usersDefault == 0,
              settings.eventsDefault == 25,
              settings.stateDefault == 75,
              settings.invite == 75,
              settings.kick == 75,
              settings.ban == 75,
              settings.redact == 75,
              settings.events["m.room.join_rules"] == 100,
              settings.events["m.room.history_visibility"] == 100,
              settings.events["m.room.name"] == 100,
              settings.events["m.room.topic"] == 100,
              settings.events["m.room.encryption"] == 100,
              settings.events["m.room.tombstone"] == 100,
              settings.events["m.room.guest_access"] == 100,
              settings.events["m.room.server_acl"] == 100,
              settings.events["m.room.power_levels"] == 100 else { return false }
        if let encrypted = settings.events["m.room.encrypted"], encrypted != 25 { return false }
        for (user, level) in settings.users {
            if let owner, user.lowercased() == owner.lowercased() {
                if level < 100 { return false }
            } else if level > 75 {
                return false
            }
        }
        return true
    }
}

/// A doc's words on their way into a group.
public struct GroupDocText: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let title: String
    public let text: String
    /// The photos the words show, still unsealed. They're sealed under new keys for the group.
    public let photos: [GroupDocPhoto]
    /// What can't come along, said before the person taps.
    public let leftOut: [String]
    /// The doc the words come from, whose marks are the person's own.
    public var source: UUID?
    /// Only once they've said so do their marks go where others read them.
    public var sharesMarks = false
    public init(title: String, text: String, photos: [GroupDocPhoto] = [], leftOut: [String] = []) {
        self.title = title
        self.text = text
        self.photos = photos
        self.leftOut = leftOut
    }
}

public struct GroupDocPhoto: Equatable, Sendable {
    public let id: UUID
    public let data: Data
    public let isPNG: Bool
    public init(id: UUID, data: Data, isPNG: Bool) {
        self.id = id
        self.data = data
        self.isPNG = isPNG
    }
}

#if DEBUG
import Foundation
import TotalityCore

extension GroupsModel {
    /// Seeds the approved mockup's `Trail Crew` pill (badge 2) and `Wasatch Book Club` invite card in memory only.
    public func applyDebugSample() {
        let channel = GroupChannel(room: "!sample-ch1:totality.app", name: "general", order: 0)
        let sampleGroup = Group(
            room: "!sample-trail-crew:totality.app",
            name: "Trail Crew",
            template: .club,
            showStatus: false,
            channels: [channel],
            members: Self.debugMembers
        )
        groups = [sampleGroup]
        verified.insert(Self.pair(sampleGroup.room, channel))
        unread[channel.room] = 2
        let now = Date()
        let invite = SharedRoomInvite(
            room: "!sample-book-club:totality.app",
            inviter: "priya",
            date: now
        )
        let linkInvite = PersistedJoinRequest(
            id: "sample-join-request",
            linkId: "sample-link",
            groupRoomId: invite.room,
            code: Data(),
            authHash: Data(),
            challenge: "sample",
            proofDeadlineSec: Int64(now.timeIntervalSince1970) + 3_600,
            status: "invited",
            receipt: nil,
            senderMxid: nil,
            groupInviteEventId: nil,
            groupName: "Wasatch Book Club",
            creatorHandle: "priya",
            createdAt: now,
            expiresAt: now.addingTimeInterval(3_600),
            joinsByItself: true
        )
        invites = [invite]
        confirmedInvites = [invite]
        verifiedLinkInvites = [invite: linkInvite]
        phase = .ready
    }

    /// Trail Crew's made-up people, so no sheet says it has none.
    static let debugMembers = [GroupMember(username: "mckay", role: .owner)]
        + ["dana", "priya", "sam", "naomi", "eli"].enumerated().map { GroupMember(username: $1, role: $0 == 0 ? .admin : .member) }

    nonisolated public static func docsLaunchState(_ state: String) -> String {
        switch state {
        case "new": "empty"
        case "fail": "failed"
        default: state
        }
    }

    public static let debugTrailCrew = "!sample-trail-crew:totality.app"

    /// Made-up Docs for screenshots of the Trail Crew group, over `applyDebugSample`. Memory only.
    public func applyDebugDocs(state: String, page: String) {
        debugDocs = true
        applyDebugSample()
        let room = Self.debugTrailCrew
        let channels = [
            GroupChannel(room: "!sample-ch1:totality.app", name: "general", order: 0),
            GroupChannel(room: "!sample-wiki:totality.app", name: "wiki", order: 1, kind: .wiki),
            GroupChannel(room: "!sample-forum:totality.app", name: "forum", order: 2, kind: .forum),
            GroupChannel(room: "!sample-calendar:totality.app", name: "calendar", order: 3, kind: .calendar),
        ]
        let folder = GroupDoc(room: "!sample-doc-trip:totality.app", docKind: .reader, order: 0)
        let notes = GroupDoc(room: "!sample-doc-notes:totality.app", docKind: .reader, order: 1)
        let garden = GroupDoc(room: "!sample-doc-garden:totality.app", docKind: .database, order: 2)
        let packing = GroupDoc(room: "!sample-doc-packing:totality.app", docKind: .list, order: 3)
        groups = [Group(room: room, name: "Trail Crew", template: .club, showStatus: false, channels: channels,
                        members: Self.debugMembers)]
        groups[0].docs = [folder, notes, garden, packing]
        debugSignIn(as: "mckay")
        for channel in channels { verified.insert(Self.pair(room, channel)) }

        func row(_ doc: GroupDoc, _ title: String, items: Int? = nil, in path: [String] = [], file: Bool = false,
                 place: Double = 0, asked: Date? = nil) -> GroupDocRowItem {
            GroupDocRowItem(
                doc: doc, preview: GroupDocPreview(docID: nil, title: title, itemCount: items, isComplete: true,
                                                   isClosed: false, hasUnreadable: false, folder: path),
                accessLevel: GroupRole.owner.rawValue, file: file ? UUID() : nil,
                folderName: file ? path.first : nil, place: place, asked: asked
            )
        }
        let trip = ["Uintas trip"]
        var rows = [
            row(folder, "Backcountry permit.pdf", in: trip, file: true, place: 1),
            row(folder, "Naomi ridge.jpg", in: trip, file: true, place: 2),
            row(folder, "2024 log.pdf", in: trip, file: true, place: 3, asked: Calendar.current.date(bySettingHour: 9, minute: 12, second: 0, of: Date())),
        ]
        rows += (1...41).map { row(folder, "Map \($0).pdf", in: trip + ["Maps"], file: true, place: Double(3 + $0)) }
        rows += (1...552).map { row(folder, "Trail photo \($0).jpg", in: trip, file: true, place: Double(44 + $0)) }
        rows += [row(notes, "Route notes"), row(garden, "Garden plan"), row(packing, "Packing", items: 9)]

        let day = Date(timeIntervalSince1970: 1_796_800_000)
        func wikiPage(_ title: String, _ body: String = "", in parent: UUID? = nil, _ order: Int) -> Wiki.Page {
            Wiki.Page(id: UUID(), author: "dana", created: day, parent: parent, title: title, body: body, order: order)
        }
        let start = wikiPage("Start here", "Everything a new member needs. Pages are below.", 0)
        let gear = wikiPage("Shared gear", in: start.id, 2)
        let pages = [start, wikiPage("How we plan a trip", in: start.id, 1), gear, wikiPage("Winter safety", in: start.id, 3),
                     wikiPage("Stoves", in: gear.id, 4), wikiPage("Tents", in: gear.id, 5), wikiPage("Water filters", in: gear.id, 6),
        ]
        // The eighth sits further down, so the front page lists three.
        wikis[channels[1].room] = Wiki(saved: pages + [wikiPage("Fuel", in: pages[4].id, 7)])

        invites = []
        confirmedInvites = []
        verifiedLinkInvites = [:]
        debugDocs = true
        debugDocsPage = page
        debugDocState = state
        debugDocHistory = nil
        if ["gfile", "comments", "m-comment", "gmarks", "gread"].contains(page) {
            debugDocHistory = ["gmarks", "gread"].contains(page) ? Self.markedNotes(readOnly: page == "gread") : Self.trailNotes(empty: state == "empty")
            docsLoadState[room] = .ready(rows)
            return
        }
        switch state {
        case "loading": docsLoadState[room] = .loading
        case "empty":
            docsLoadState[room] = .empty
            wikis[channels[1].room] = Wiki(saved: [])
        case "failed":
            docsLoadState[room] = .error("Check your connection and try again.")
        default:
            docsLoadState[room] = .ready(rows)
            if page == "gdocs", state == "sample" {
                let left = (0..<284).map { GroupFolder.File(name: "Photo \($0).jpg", folder: trip) { throw CancellationError() } }
                folderUploads[room] = GroupFolderUpload(id: UUID(), name: "Uintas trip", total: 596, left: left)
            }
        }
    }
}
#endif

#if DEBUG
extension GroupsModel {
    static func sampleDocLevel(_ history: SharedRoomHistory) -> Int {
        history.members.first { $0.username.lowercased() == "mckay" }?.level ?? 0
    }

    /// Route notes with two authors. A later role change keeps both earlier marks.
    static func markedNotes(readOnly: Bool = false) -> SharedRoomHistory {
        var history = trailNotes(empty: false)
        let marks: [(String, String, String, String?)] = [
            ("Dana", "highlight", "microspikes on at the bridge", nil),
            ("mckay", "comment", "second cairn", "Flag it on the way up.")]
        let posts = marks.enumerated().compactMap { number, made -> SharedRoomEvent? in
            let (author, kind, words, note) = made
            var mark: [String: Any] = [
                "id": UUID().uuidString, "kind": kind, "color": number == 0 ? "yellow" : "blue", "spots": [Any](),
                "passage": words, "made": Double(number), "anchor": ["quote": words, "before": "", "after": "", "start": 0]]
            if let note { mark["body"] = note }
            let body: [String: Any] = ["v": 1, "kind": GroupDocMarkKind.added, "mark": mark]
            return (try? JSONSerialization.data(withJSONObject: body)).map {
                .post(id: "mark\(number)", sender: author, date: .now, body: String(decoding: $0, as: UTF8.self))
            }
        }
        var events = history.events + posts
        var members = history.members
        if readOnly {
            events.append(.roles(["Dana": 75, "mckay": 0]))
            members = [SharedRoomMember(username: "Dana", level: 75), SharedRoomMember(username: "mckay", level: 0)]
        }
        history = SharedRoomHistory(events: events, members: members, isEncrypted: true)
        return history
    }

    static func trailNotes(empty: Bool) -> SharedRoomHistory {
        let words = empty ? [] : [
            "Leave the [Lake Blanche](https://maps.apple.com/?q=Lake%20Blanche%20Utah) lot by 7. The first mile is icy, so microspikes on at the bridge.",
            "Dana is typing here and the turn at the second cairn is easy to miss.",
            "> [!WARNING]\n> No fires above 10,000 feet."
        ]
        let blocks = words.enumerated().map { index, text in
            ["id": UUID().uuidString, "order": index + 1, "text": text, "rev": 1, "deleted": false] as [String: Any]
        }
        let body: [String: Any] = ["v": 1, "kind": "doc", "docID": UUID().uuidString, "title": "Route notes", "blocks": blocks]
        let data = (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
        var events: [SharedRoomEvent] = [
            .roles(["mckay": 100, "Dana": 75]),
            .post(id: "notes", sender: "Dana", date: .now, body: String(decoding: data, as: UTF8.self))
        ]
        if !empty {
            for (id, author, text) in [("bench", "Dana", "The spot by Naomi is too close. Let’s use the bench above it."),
                                       ("agree", "mckay", "Agreed, it’s flatter too."), ("map", "mckay", "Map updated.")] {
                if let body = try? GroupDocCommentPost(text: text).encoded() {
                    events.append(.post(id: id, sender: author, date: .now, body: body))
                }
            }
            if let change = try? GroupCommentChange(.resolve, event: "map").encoded() {
                events.append(.post(id: "resolved", sender: "mckay", date: .now, body: change))
            }
        }
        return SharedRoomHistory(events: events, members: [SharedRoomMember(username: "mckay", role: .owner),
                                                          SharedRoomMember(username: "Dana", level: 75)],
                                 isEncrypted: true)
    }
}
#endif

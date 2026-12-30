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
            members: []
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

    public static let debugTrailCrew = "!sample-trail-crew:totality.app"

    /// Made-up Docs for screenshots of the Trail Crew group, over `applyDebugSample`. Memory only.
    public func applyDebugDocs(state: String, page: String) {
        applyDebugSample()
        let room = Self.debugTrailCrew
        let channels = [
            GroupChannel(room: "!sample-ch1:totality.app", name: "general", order: 0),
            GroupChannel(room: "!sample-wiki:totality.app", name: "wiki", order: 1, kind: .wiki),
            GroupChannel(room: "!sample-forum:totality.app", name: "forum", order: 2, kind: .forum),
            GroupChannel(room: "!sample-calendar:totality.app", name: "calendar", order: 3, kind: .calendar),
        ]
        let members = ["dana", "priya", "sam", "naomi", "eli"].enumerated().map {
            GroupMember(username: $1, role: $0 == 0 ? .admin : .member)
        }
        let folder = GroupDoc(room: "!sample-doc-trip:totality.app", docKind: .reader, order: 0)
        let notes = GroupDoc(room: "!sample-doc-notes:totality.app", docKind: .reader, order: 1)
        let garden = GroupDoc(room: "!sample-doc-garden:totality.app", docKind: .database, order: 2)
        let packing = GroupDoc(room: "!sample-doc-packing:totality.app", docKind: .list, order: 3)
        groups = [Group(room: room, name: "Trail Crew", template: .club, showStatus: false, channels: channels,
                        members: [GroupMember(username: "mckay", role: .owner)] + members)]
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
                     wikiPage("Where we meet", in: nil, 7)].map { page in
            var page = page
            // One front page, so the list opens straight onto it.
            if page.title == "Where we meet" { page.parent = start.id }
            return page
        }
        wikis[channels[1].room] = Wiki(saved: pages)

        invites = []
        confirmedInvites = []
        verifiedLinkInvites = [:]
        debugDocs = true
        debugDocsPage = page
        switch state {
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

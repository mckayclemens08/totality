import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups
@testable import TotalityReader

@MainActor
@Suite("A writing page received after joining")
struct WritingCopyTests {
    @Test func onlyTheCopyIsReadable() throws {
        let host = ReaderGroupDocHost()
        let text = "Take the rope and a stove."
        let made = try host.initialPayloads(title: "Gear", text: text)
        let rope = try #require(ReaderMark.held(.highlight, over: (text as NSString).range(of: "rope"), in: text))
        let stove = try #require(ReaderMark.held(.highlight, over: (text as NSString).range(of: "stove"), in: text))
        let roles = ["owner": 100, "admin": 75, "dana": 50, "new": 0]
        func replay(_ posts: [(String, String)], gap: Bool = false) -> GroupDocReplay {
            var events: [SharedRoomEvent] = [.roles(roles)]
            if gap { events.append(.unreadable(id: "old", sender: "owner", date: .now)) }
            for (sender, body) in posts {
                let id = String(events.count)
                events.append(.post(id: id, sender: sender, date: .now, body: body))
            }
            let history = SharedRoomHistory(events: events, members: roles.map {
                SharedRoomMember(username: $0.key, level: $0.value)
            }, isEncrypted: true)
            return GroupDocReplay.replay(history, expectedDocID: made.docID, owner: "owner")
        }
        let before = made.payloads.map { ("owner", $0) } + [
            ("dana", try RoomMarkPost.adding(rope, to: made.docID)),
            ("dana", try RoomMarkPost.adding(stove, to: made.docID)),
            ("dana", try RoomMarkPost.removing(stove.id, from: made.docID))
        ]
        let admin = try GroupsModel.docCopy(host, room: "gear", replay: replay(before), ownerCopy: false)
        #expect(!admin.contains(where: GroupDocMarkKind.isMark))
        let answered = before + admin.map { ("admin", $0) }
        #expect(GroupsModel.needsOwnerMarks(replay(answered).sanitizedHistory, owner: "owner"))
        let copy = try GroupsModel.docCopy(host, room: "gear", replay: replay(answered), ownerCopy: true)
        let sent = copy.map { ("owner", $0) }
        let received = replay(sent, gap: true)
        #expect(received.isComplete && !received.hasUncoveredGap)
        #expect(SharedDocState.build(room: "gear", history: received.sanitizedHistory).text == text)
        let marks = RoomMarkList.read(received.sanitizedHistory).marks
        #expect(marks.map(\.author) == ["dana"])
        #expect(marks.map(\.mark.id) == [rope.id])
        #expect(!GroupsModel.needsOwnerMarks(replay(answered + sent).sanitizedHistory, owner: "owner"))
        #expect(RoomMarkList.read(replay(answered + sent).sanitizedHistory).marks.count == 1)
    }

    #if DEBUG
    @Test func sampleRolesAndMarks() {
        for reading in [false, true] {
            let history = GroupsModel.markedNotes(readOnly: reading)
            #expect(GroupsModel.sampleDocLevel(history) == (reading ? 0 : 100))
            let replay = GroupDocReplay.replay(history, owner: "mckay")
            #expect(replay.isComplete)
            #expect(RoomMarkList.read(replay.sanitizedHistory).marks.map(\.author) == ["Dana", "mckay"])
        }
    }
    #endif
}

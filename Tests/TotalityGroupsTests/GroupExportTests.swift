import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

@MainActor
private final class FakeTranscript: GroupTranscript {
    var lines: [String: [TranscriptLine]] = [:]
    var failing: Set<String> = []
    func scan(channel: String, limit: Int, receive: @escaping @MainActor @Sendable ([TranscriptLine]) async throws -> Void) async throws {
        // Newest first in pages of two, as the real timeline gives them.
        let all = Array((lines[channel] ?? []).sorted { $0.date > $1.date }.prefix(limit))
        var index = 0
        while index < all.count {
            try await receive(Array(all[index..<min(index + 2, all.count)]))
            index += 2
            if failing.contains(channel) { throw SharedRoomError.failed("Lost the connection.") }
        }
    }
}

@MainActor
@Suite("Decrypted group export")
struct GroupExportTests {
    @Test func zipFileWriterMakesAValidZip() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("big.bin")
        try Data((0..<3_000_000).map { UInt8($0 % 251) }).write(to: file)
        let zipURL = folder.appendingPathComponent("out.zip")
        let zip = try ZipFileWriter(url: zipURL)
        try zip.add("Documents/Notes.md", Data("# Notes\n".utf8))
        #expect(zip.uniqueName("Documents/Notes.md") == "Documents/Notes 2.md")
        try zip.add("Documents/big.bin", file: file)
        try zip.finish()

        let check = Process()
        check.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        check.arguments = ["-tq", zipURL.path]
        check.standardOutput = FileHandle.nullDevice
        try check.run()
        check.waitUntilExit()
        #expect(check.terminationStatus == 0)
        // The in-memory writer shares the same format and checksum.
        #expect(ZipWriter.crc32(Data("The quick brown fox jumps over the lazy dog".utf8)) == 0x414F_A339)
    }

    @Test func namesAreFileSafeAndChatLinesReadable() {
        #expect(GroupsModel.fileSafe("Q4 / Budget: draft?") == "Q4 - Budget- draft-")
        #expect(GroupsModel.fileSafe("  ..  ") == "Untitled")
        let line = TranscriptLine(room: "!c:x", event: "$e", text: "Print pickup at 10:30", sender: "ana",
                                  date: Date(timeIntervalSince1970: 1_800_000_000), thread: nil)
        #expect(GroupsModel.chatLine(line).hasSuffix("@ana: Print pickup at 10:30"))
    }

    @Test func longNamesKeepTheirExtensionAndCaseCollisionsGetNumbered() throws {
        let long = String(repeating: "Quarterly production schedule ", count: 5) + ".pdf"
        let safe = GroupsModel.fileSafe(long)
        #expect(safe.hasSuffix(".pdf"))
        #expect(safe.count <= 84)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let zip = try ZipFileWriter(url: folder.appendingPathComponent("z.zip"))
        try zip.add("Notes.md", Data())
        #expect(zip.uniqueName("notes.md") == "notes 2.md")
    }

    @Test func chatReadsOldestFirstWithRepliesUnderTheirRootAndIndentedLines() {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let root = TranscriptLine(room: "!c:x", event: "$root", text: "Which cover?", sender: "ana", date: base, thread: nil)
        let later = TranscriptLine(room: "!c:x", event: "$later", text: "Agenda:\n1. proofs", sender: "sam", date: base.addingTimeInterval(120), thread: nil)
        let reply = TranscriptLine(room: "!c:x", event: "$reply", text: "Cover B", sender: "mckay", date: base.addingTimeInterval(300), thread: "$root")
        let text = GroupsModel.chatText([later, reply, root])
        let rows = text.split(separator: "\n").map(String.init)
        #expect(rows.count == 4)
        #expect(rows[0].hasSuffix("@ana: Which cover?"))
        #expect(rows[1].contains("↳") && rows[1].hasSuffix("@mckay: Cover B"))
        #expect(rows[2].hasSuffix("@sam: Agenda:"))
        #expect(rows[3].hasPrefix(" ") && rows[3].hasSuffix("1. proofs"))
    }

    @Test func aFailedChannelKeepsWhatWasReadAndIsListed() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let transcript = FakeTranscript()
        owner.transcript = transcript
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        let general = try #require(owner.channels(of: try live(owner, room)).first)
        let now = Date()
        transcript.lines[general.room] = (0..<5).map {
            TranscriptLine(room: general.room, event: "$\($0)", text: "Message \($0)", sender: "mckay", date: now.addingTimeInterval(Double($0)), thread: nil)
        }
        transcript.failing = [general.room]
        let file = try await owner.exportGroup(try live(owner, room), includeDocs: false, includeChat: true) { _, _ in }
        defer { GroupsModel.removeUnsavedExports() }
        #expect(file.missing == ["#\(general.name)"])
    }

    @Test func ownerExportsDocsAndChatButNotDisappearingMessages() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        owner.docHosts = [.reader: StubGroupDocHost(docKind: .reader)]
        let transcript = FakeTranscript()
        owner.transcript = transcript
        let room = try #require(await owner.create(name: "Studio North", template: .workplace, showStatus: false))
        #expect(await owner.topUpDocPool(in: try live(owner, room)))
        _ = try #require(await owner.createHostedDoc(kind: .reader, title: "Print guide", in: try live(owner, room)))
        let general = try #require(owner.channels(of: try live(owner, room)).first { $0.name == "general" })
        transcript.lines[general.room] = [
            TranscriptLine(room: general.room, event: "$1", text: "Proofs are in", sender: "mckay", date: .now, thread: nil),
            TranscriptLine(room: general.room, event: "$2", text: "Gone in 10 seconds", sender: "mckay", date: .now, thread: nil, expires: .now.addingTimeInterval(10)),
        ]

        let scope = owner.exportScope(of: try live(owner, room))
        #expect(scope.docs.count == 1)
        #expect(scope.channels.count == 2)
        var lines: [String] = []
        let file = try await owner.exportGroup(try live(owner, room), includeDocs: true, includeChat: true) { line, _ in lines.append(line) }
        defer { GroupsModel.removeUnsavedExports() }
        #expect(file.url.lastPathComponent == "Studio North.zip")
        #expect(lines.contains("Preparing document 1 of 1"))
        #expect(lines.contains("Preparing #general"))

        let list = Process()
        list.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        list.arguments = ["-p", file.url.path, "Chat/general.txt"]
        let pipe = Pipe()
        list.standardOutput = pipe
        try list.run()
        list.waitUntilExit()
        let chat = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(chat.contains("Proofs are in"))
        #expect(!chat.contains("Gone in 10 seconds"))

        GroupsModel.removeUnsavedExports()
        #expect(!FileManager.default.fileExists(atPath: file.url.path))
    }

    @Test func membersCantExportAndEmptyScopeSaysSo() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        await #expect(throws: GroupExportError.nothingReadable) {
            _ = try await owner.exportGroup(try live(owner, room), includeDocs: true, includeChat: false) { _, _ in }
        }
        #expect(await owner.invite("priya", as: .member, to: try live(owner, room)))
        rooms.me = "priya"
        try await rooms.accept(room)
        let member = GroupsModel(rooms: rooms)
        await member.load()
        #expect(!member.canExport(try live(member, room)))
        await #expect(throws: GroupExportError.notAllowed) {
            _ = try await member.exportGroup(try live(member, room), includeDocs: true, includeChat: true) { _, _ in }
        }
    }
}

private struct NoExportGroup: Error {}

@MainActor private func live(_ model: GroupsModel, _ room: String) throws -> Group {
    guard let group = model.group(room) else { throw NoExportGroup() }
    return group
}

import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

@MainActor
private final class FakeTranscript: GroupTranscript {
    var lines: [String: [TranscriptLine]] = [:]
    func scan(channel: String, receive: @escaping @MainActor @Sendable ([TranscriptLine]) async throws -> Void) async throws {
        try await receive(lines[channel] ?? [])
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

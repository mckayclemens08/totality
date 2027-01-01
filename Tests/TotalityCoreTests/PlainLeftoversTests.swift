import Foundation
import Testing
@testable import TotalityCore

@Suite(ScratchFolder())
struct PlainLeftoversTests {
    @Test func readableCopiesGoAndOtherFilesStay() throws {
        let folder = ScratchFolder.root.appendingPathComponent("leftovers-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let gone = ["SharedCards", "MessagesVideo", "camera-movie-1.mov", "chooser-movie-1.mov", "totality-1.mov", "photo-1.jpg", "voice-\(UUID().uuidString).m4a", "voice-42s-0123-1a2b3c4d.m4a", "GPXExport-1", UUID().uuidString, UUID().uuidString + ".m4a"]
        let kept = ["sync-incoming", "MailRules", "WritingRules", "CFNetworkDownload_x.tmp"]
        for name in gone + kept { try Data("x".utf8).write(to: folder.appendingPathComponent(name)) }
        PlainLeftovers.sweep(in: folder)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == kept.sorted())
    }
}

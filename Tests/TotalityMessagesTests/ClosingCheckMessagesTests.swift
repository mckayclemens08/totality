import Foundation
import Testing
@testable import TotalityMessages

@Suite("Closing check — Messages")
struct ClosingCheckMessagesTests {
    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// The mic keeps the touch it got: the recorder lies over the chat (not a sheet, which would cancel the
    /// gesture), and neither the button nor its gesture depends on whether it's recording.
    @Test func holdingTheMicKeepsItsTouchUnderTheRecorder() throws {
        let chat = try source("Sources/TotalityMessages/Views/ChatView.swift")
        #expect(chat.contains(".overlay(alignment: .bottom) {\n            if showingVoiceRecorder {\n                BottomDock {"))
        #expect(chat.contains("} else if !canSend, onCamera != nil || onVoice != nil {"))
        let busy = try #require(chat.range(of: "private var composerBusy: Bool {"))
        #expect(!chat[busy.upperBound...].prefix(200).contains("Voice"))
        #expect(chat.contains(".onEnded { onVoice(.lift($0.translation)) })"))
    }

    @Test func blockOrReportShowsItOpensMore() throws {
        #expect(try source("Sources/TotalityMessages/Views/ChatPersonCard.swift")
            .contains("danger(\"Block or report\"); Chevron()"))
    }
}

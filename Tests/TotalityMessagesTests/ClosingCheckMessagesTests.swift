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

    /// MatrixRustSDK is only in the app target. Cover both the queued attachment
    /// path and direct sends here, including the boundary with upload parameters.
    @Test func previewFieldsAreOnlyInEncryptedRoomMediaInfo() throws {
        let service = try source("App/Totality/MatrixMessagesService.swift")
        for (signature, count) in [("upload(_ attachment: ComposerUpload", 2),
                                   ("sendPhoto(_ photo: OutgoingPhoto", 1),
                                   ("sendVideo(_ video: OutgoingVideo", 1)] {
            let start = try #require(service.range(of: "    func " + signature))
            let method = try #require(service[start.upperBound...].components(separatedBy: "\n    }").first)
            let guardRange = try #require(method.range(of: "guard await room.isEncrypted() else"))
            let info = method[guardRange.upperBound...]
            #expect(info.components(separatedBy: "blurhash: await ChatPreview.field(").count == count + 1)
            #expect(method.components(separatedBy: "ChatPreview.field(").count == count + 1)
            let params = try #require(info.range(of: "UploadParameters("))
            #expect(!info[params.lowerBound...].contains("ChatPreview"))
        }
        #expect(service.components(separatedBy: "ChatPreview.field(").count == 5)
        #expect(service.contains("ChatPreview(field: image.info?.blurhash"))
        #expect(service.contains("ChatPreview(field: video.info?.blurhash"))
    }
}

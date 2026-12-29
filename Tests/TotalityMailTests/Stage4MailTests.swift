import Foundation
import Testing
@testable import TotalityMail

@Suite("Stage 4 — Mail")
struct Stage4MailTests {
    @Test("MAIL-20 undo send delay defaults to 10s and persists 5/10/20s")
    func undoSendDelaySettings() {
        let suite = "stage4-mail-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(MailUndoSendDelay.current(defaults) == .ten)
        #expect(MailTiming.undoSend == .seconds(10))
        #expect(MailTiming.undo == .seconds(5))

        MailUndoSendDelay.save(.five, defaults)
        #expect(MailUndoSendDelay.current(defaults) == .five)

        MailUndoSendDelay.save(.twenty, defaults)
        #expect(MailUndoSendDelay.current(defaults) == .twenty)
        #expect(MailUndoSendDelay.twenty.duration == .seconds(20))
    }
}

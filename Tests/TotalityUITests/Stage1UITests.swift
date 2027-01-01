import Foundation
import Testing
@testable import TotalityCore
@testable import TotalityUI

@Suite("Stage 1 UI primitives")
struct Stage1UITests {
    @Test("NoticeDuration matches Ruling C4 / GAP-71 (4s plain, 5s with Undo)")
    func noticeDurations() {
        #expect(NoticeDuration.plain == 4)
        #expect(NoticeDuration.undo == 5)
        #expect(NoticeDuration.seconds(hasUndo: false) == 4)
        #expect(NoticeDuration.seconds(hasUndo: true) == 5)

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let plain = ToastNotice(message: "Saved", hasUndo: false, now: now)
        let undo = ToastNotice(message: "Deleted", hasUndo: true, now: now)
        #expect(plain.expiresAt.timeIntervalSince(now) == 4)
        #expect(undo.expiresAt.timeIntervalSince(now) == 5)
    }

    @Test("Haptics helper emits allowed events only")
    @MainActor
    func hapticsEvents() {
        var seen: [Haptics.Event] = []
        Haptics.observer = { seen.append($0) }
        defer { Haptics.observer = nil }

        Haptics.play(.toggle)
        Haptics.play(.done)
        Haptics.play(.send)
        Haptics.play(.drop)
        Haptics.play(.fail)
        #expect(seen == [.toggle, .done, .send, .drop, .fail])
    }

    @Test("Approved mockup palette tokens exist in light and dark modes")
    func mockupPaletteTokens() {
        #expect(Theme.light.clay.hex == 0xB9583A)
        #expect(Theme.dark.clay.hex == 0xEC8F6B)
        #expect(Theme.light.teal.hex == 0x23766F)
        #expect(Theme.dark.teal.hex == 0x62BDB2)
        #expect(Theme.light.plum.hex == 0x7A4A80)
        #expect(Theme.dark.plum.hex == 0xC394CA)
        #expect(Theme.light.gold.hex == 0x96650F)
        #expect(Theme.dark.gold.hex == 0xE0B05C)
        #expect(Theme.light.pine.hex == 0x2F6B54)
        #expect(Theme.dark.pine.hex == 0x79BD9B)
        #expect(Theme.light.blue.hex == 0x2F6794)
        #expect(Theme.dark.blue.hex == 0x83B7E2)
        #expect(Theme.light.eventFill.hex == 0xFCECD8)
        #expect(Theme.dark.eventFill.hex == 0x46341F)
        #expect(Theme.light.highlightYellow.hex == 0xFFE27A)
        #expect(Theme.dark.highlightYellow.hex == 0x6B5712)
    }

    @Test("OutboxBanner shows only when items need attention (OUT-01)")
    @MainActor
    func outboxBannerVisibility() {
        final class FakeOutbox: OutboxSource {
            var outboxItems: [OutboxItem]
            init(_ items: [OutboxItem]) { self.outboxItems = items }
            func retryOutbox(_ id: String) async {}
            func cancelOutbox(_ id: String) async {}
            func reviewOutbox(_ id: String) -> Bool { true }
        }
        let outbox = Outbox()
        outbox.setOffline(true)
        outbox.register(FakeOutbox([
            OutboxItem(id: "w1", module: .messages, title: "Draft", detail: "Chat", state: .waiting)
        ]), for: .messages)
        #expect(!OutboxBanner.shows(outbox))

        outbox.register(FakeOutbox([
            OutboxItem(id: "f1", module: .messages, title: "Draft", detail: "Chat", state: .failed)
        ]), for: .messages)
        #expect(OutboxBanner.shows(outbox))
    }

    @Test("RowAction roles and IDs stay distinct (C2, C3)")
    func rowActions() {
        let a = RowAction("Mark read", systemImage: "envelope.open", role: .positive) {}
        let b = RowAction("Archive", systemImage: "archivebox", role: .tidy) {}
        let c = RowAction("Delete", systemImage: "trash", role: .destructive) {}
        #expect(a.role == .positive)
        #expect(b.role == .tidy)
        #expect(c.role == .destructive)
        #expect(Set([a.id, b.id, c.id]).count == 3)
    }
}

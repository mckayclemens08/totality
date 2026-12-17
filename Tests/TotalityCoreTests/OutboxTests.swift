import Foundation
import Testing
@testable import TotalityCore

@MainActor
private final class FakeSource: OutboxSource {
    var outboxItems: [OutboxItem]
    var retried: [String] = []
    var cancelled: [String] = []
    init(_ items: [OutboxItem]) { outboxItems = items }
    func retryOutbox(_ id: String) async { retried.append(id) }
    func cancelOutbox(_ id: String) async {
        cancelled.append(id)
        outboxItems.removeAll { $0.id == id }
    }
    func reviewOutbox(_ id: String) -> Bool { id == "doc" }
}

@MainActor
struct OutboxTests {
    @Test func collectsOrdersAndRoutes() async {
        let outbox = Outbox()
        #expect(outbox.items.isEmpty)
        let messages = FakeSource([
            OutboxItem(id: "m1", module: .messages, title: "On my way", detail: "Messages · Jordan Lee", state: .waiting, canCancel: true),
            OutboxItem(id: "m2", module: .messages, title: "Saturday route", detail: "Messages · Boulder crew", state: .failed, canRetry: true),
        ])
        let reader = FakeSource([OutboxItem(id: "doc", module: .reader, title: "Packing list", detail: "Reader · Two versions", state: .needsReview)])
        outbox.register(messages, for: .messages)
        outbox.register(reader, for: .reader)
        #expect(outbox.items.map(\.id) == ["m2", "doc", "m1"])
        #expect(outbox.waitingCount == 2)

        await outbox.retry(outbox.items[0])
        #expect(messages.retried == ["m2"])
        var reviewed: ModuleID?
        outbox.onReview = { reviewed = $0 }
        outbox.review(outbox.items[1])
        #expect(reviewed == .reader)
        await outbox.cancel(outbox.items[2])
        #expect(messages.cancelled == ["m1"])
        #expect(outbox.items.map(\.id) == ["m2", "doc"])

        outbox.reset()
        #expect(outbox.items.isEmpty)
    }
}

import Foundation
import Testing
@testable import TotalityMessages

@Suite struct ChannelThreadsTests {
    private func message(_ id: String, _ body: String, at minute: Int, root: String? = nil,
                         deleted: Bool = false) -> ChatMessage {
        var message = ChatMessage(id: id, sender: "@ana:home", body: body, isOwn: false,
                                  time: Date(timeIntervalSince1970: Double(minute * 60)),
                                  kind: deleted ? .deleted : .text, matrixEventID: id)
        message.threadRoot = root
        return message
    }

    @Test func repliesStayOutOfTheChannelAndCountOnce() {
        let cover = message("$cover", "Which cover should we print?", at: 1)
        let stock = message("$stock", "Use coated stock for inserts.", at: 2)
        let first = message("$first", "The blue one.", at: 3, root: cover.id)
        let last = message("$last", "Agreed. I’ll send the proof.", at: 5, root: cover.id)
        let deleted = message("$deleted", "Message deleted", at: 6, root: cover.id, deleted: true)
        let rows = ChannelThreads.transcript([cover, stock, last, first, last, deleted])
        #expect(rows.map(\.id) == [cover.id, stock.id])
        #expect(rows.first?.threadActivity == ThreadActivity(count: 2, latest: last.time))
        #expect(rows.last?.threadActivity == nil)
    }

    @Test func focusedTimelinePlacesRootBeforeReplies() {
        let root = message("$proof", "Is the proof ready?", at: 1)
        let first = message("$printing", "It’s printing.", at: 2, root: root.id)
        let second = message("$ready", "Ready for pickup.", at: 3, root: root.id)
        let other = message("$blue", "Blue.", at: 4, root: "$cover")
        #expect(ChannelThreads.focused([first, other, root, second], root: root.id) == [root, first, second])
    }

    @Test func summaryIncludesEarlierPages() {
        var cover = message("$cover", "Which cover should we print?", at: 1)
        let reply = message("$blue", "Blue.", at: 9, root: cover.id)
        cover.threadActivity = ThreadActivity(count: 6, latest: reply.time)
        #expect(ChannelThreads.transcript([cover, reply]).first?.threadActivity == cover.threadActivity)
    }

    @Test func listMergesOlderRootsInLatestReplyOrder() {
        let pickup = message("$pickup", "When is pickup?", at: 1)
        let cover = message("$cover", "Which cover should we print?", at: 2)
        let stock = message("$stock", "Use coated stock for inserts.", at: 3)
        let blue = message("$blue", "Blue.", at: 4, root: cover.id)
        let time = message("$time", "At ten tomorrow.", at: 5, root: pickup.id)
        let older = ChannelThreads.transcript([pickup, time])
        let live = ChannelThreads.transcript([cover, stock, blue])
        let list = ChannelThreads.list(live, additional: older + live)
        #expect(list.map(\.id) == [pickup.id, cover.id])
        #expect(list.first?.threadActivity?.count == 1)
        #expect(ChannelThreads.list([stock], additional: []).isEmpty)
    }

    @Test func deletedRootOverridesOlderPageAndOrphansStayHidden() {
        let original = message("$proof", "Is the proof ready?", at: 1)
        let reply = message("$ready", "Ready for pickup.", at: 2, root: original.id)
        let removed = message(original.id, "Message deleted", at: 1, deleted: true)
        let live = ChannelThreads.transcript([removed, reply])
        #expect(live == [removed])
        #expect(ChannelThreads.transcript([reply]).isEmpty)
        #expect(ChannelThreads.list(live, additional: ChannelThreads.transcript([original, reply])).isEmpty)
    }

    @Test func onlyPendingLocalEchoesCanOmitTheRoot() {
        let unrelated = message("$other", "I’ll order the paper.", at: 2)
        let pending = ChatMessage(id: "local", sender: "@me:home", body: "Thanks!", isOwn: true,
                                  time: unrelated.time, state: .sending)
        let sent = ChatMessage(id: "sent", sender: pending.sender, body: pending.body, isOwn: true,
                               time: pending.time, matrixEventID: "$sent")
        #expect(ChannelThreads.focused([unrelated, pending, sent], root: "$proof") == [pending])
    }

    @Test func largerSummaryWinsInEitherOrder() {
        var fetched = message("$proof", "Is the proof ready?", at: 1)
        var live = message("$proof", "Is the final proof ready?", at: 1)
        fetched.threadActivity = ThreadActivity(count: 8, latest: fetched.time)
        live.threadActivity = ThreadActivity(count: 2, latest: live.time.addingTimeInterval(60))
        let merged = ChannelThreads.list([live], additional: [fetched]).first
        #expect(merged?.body == live.body)
        #expect(merged?.threadActivity == ThreadActivity(count: 8, latest: live.threadActivity?.latest))
        #expect(ChannelThreads.list([fetched], additional: [live]).first?.threadActivity == merged?.threadActivity)
    }

    @MainActor @Test func focusedChatLeavesChannelWatermarkAlone() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let channel = FakeChannel()
        let root = message("$proof", "Is the proof ready?", at: 2)
        let reply = message("$ready", "Ready for pickup.", at: 4, root: root.id)
        let key = "messages.viewedUpTo." + channel.id
        defaults.set(root.time, forKey: key)
        channel.startingSetting = DisappearingState(setting: .afterViewing, since: .distantPast)
        channel.startingMessages = [root, reply]
        let chat = ChatModel(channel: channel, defaults: defaults, threadRoot: root.id)
        await chat.start()
        for _ in 0..<100 where chat.messages.isEmpty || chat.disappearing != .afterViewing { await Task.yield() }
        #expect(chat.disappearing == .afterViewing)
        #expect(chat.messages.map(\.id) == [root.id, reply.id])
        chat.close()
        #expect(defaults.object(forKey: key) as? Date == root.time)
        #expect(chat.messages.map(\.id) == [root.id, reply.id])
    }

    @MainActor @Test func focusedChatDoesNotDeleteExpiredMessages() async {
        let channel = FakeChannel()
        var reply = ChatMessage(id: "$ready", sender: "@ana:home", body: "Ready for pickup.",
                                isOwn: false, time: Date(), matrixEventID: "$ready")
        reply.threadRoot = "$proof"
        channel.startingSetting = DisappearingState(setting: .day, since: .distantPast)
        channel.startingMessages = [
            ChatMessage(id: "$proof", sender: "@me:home", body: "Is the proof ready?", isOwn: true,
                        time: Date(timeIntervalSince1970: 60), matrixEventID: "$proof"), reply
        ]
        let chat = ChatModel(channel: channel, threadRoot: "$proof")
        await chat.start()
        for _ in 0..<100 where chat.messages.isEmpty || chat.disappearing != .day { await Task.yield() }
        #expect(chat.messages.map(\.id) == [reply.id])
        #expect(chat.disappearing == .day)
        await chat.removeDue()
        #expect(channel.deleted.isEmpty)
        chat.close()
    }
}

import Foundation
import SwiftUI
import Testing
import TotalityCore
import TotalityUI
@testable import TotalityMessages
#if canImport(UIKit)
import UIKit
#endif

@MainActor
@Suite struct MessageSheetTests {
    private func connected() async -> (MessagesModel, FakeService) {
        let account = UUID().uuidString.lowercased()
        let service = FakeService(account: account, user: "test_account1", chats: [])
        let defaults = UserDefaults(suiteName: account)!
        let messages = MessagesModel(account: { account }, connector: { _ in service }, defaults: defaults)
        await messages.connect()
        return (messages, service)
    }

    @Test func oneOrSeveralRecipientsUseExistingChatRules() async {
        let (messages, service) = await connected()
        service.known = ["dana_w", "sam_okafor"]
        #expect(await messages.startSelection([]) == nil)
        #expect(await messages.startSelection(["dana_w"]) == "!dm-dana_w")
        #expect(await messages.startSelection(["dana_w", "sam_okafor"]) == "!group")
        #expect(await messages.startSelection(Array(repeating: "sam_okafor", count: 20)) == nil)
        #expect(service.actions.filter { $0.hasPrefix("group ") }.count == 1)
    }

    @Test func channelSwitchAndQuickReactionsRespectRoomPermissions() async throws {
        #expect(ChannelSettings.events(reactions: true) == ChannelSettings.followerEvents)
        #expect(ChannelSettings.events(reactions: false)["m.reaction"] == ChannelPower.post)
        #expect(ChannelSettings.events(reactions: false)["m.room.redaction"] == ChannelPower.react)
        let channel = FakeChannel()
        channel.channelAccess = .init(level: 0, reactions: false)
        let post = ChatMessage(id: "post", sender: "ana", body: "Snow", isOwn: false, time: Date())
        channel.startingMessages = [post]
        let chat = ChatModel(channel: channel)
        defer { chat.close() }
        await chat.start(markingRead: false)
        for _ in 0..<100 where chat.messages.isEmpty { await Task.yield() }
        #expect(chat.latestReactablePost == nil)
        await chat.toggleReaction("👍", on: post)
        #expect(channel.reactions.isEmpty)
        channel.channelAccess = .init(level: 0)
        let target = try #require(chat.latestReactablePost)
        await chat.toggleReaction("👍", on: target)
        #expect(channel.reactions == ["👍@post"])
        #expect(channel.sent.isEmpty)
    }

    @Test func timerOnlyBecomesDefaultAfterSuccessfulChange() async {
        #expect(Disappearing.allCases.map(\.choiceTitle) == ["Off", "After viewing", "1 hour", "24 hours", "7 days"])
        let (messages, service) = await connected()
        let channel = FakeChannel()
        let chat = ChatModel(channel: channel, ownUserID: service.userID)
        defer { chat.close() }
        channel.failSending = true
        await messages.changeTimer(.week, in: chat, forNewChats: true)
        #expect(messages.newChatsDisappear == .off)
        channel.failSending = false
        await messages.changeTimer(.day, in: chat, forNewChats: true)
        #expect(messages.newChatsDisappear == .day && channel.settings == [.day])
        await messages.changeTimer(.hour, in: chat, forNewChats: false)
        #expect(messages.newChatsDisappear == .day && chat.disappearing == .hour)
    }

    @Test func leaveRechecksRosterAndRequiresSuccessfulHandoff() async {
        let (messages, service) = await connected()
        let channel = FakeChannel()
        channel.isGroup = true
        let chat = ChatModel(channel: channel, ownUserID: service.userID)
        defer { chat.close() }
        let next = MessagesUsername.matrixID("test_account2")
        channel.roster = [.init(id: service.userID, level: ChannelPower.owner), .init(id: next, level: 0),
                          .init(id: "invitation", level: 0, invited: true)]
        let members = await chat.loadMembers()
        #expect(LeaveChoice.candidates(members, own: service.userID).map(\.id) == [next])
        #expect(await !LeaveChoice.confirm(chat: chat, messages: messages, selected: nil))
        #expect(await !LeaveChoice.confirm(chat: chat, messages: messages, selected: "invitation"))
        #expect(await !LeaveChoice.confirm(chat: chat, messages: messages, selected: next))
        #expect(!service.actions.contains("leave !chat"))
        channel.promotion = { id, flag in
            #expect(id == next && flag)
            #expect(!service.actions.contains("leave !chat"))
        }
        #expect(await LeaveChoice.confirm(chat: chat, messages: messages, selected: next))
        #expect(service.actions.filter { $0 == "leave !chat" }.count == 1)
    }

    #if DEBUG
    @Test(arguments: ["newmsg", "newchannel", "broadcast", "thread", "camera", "openonce",
                      "disappear", "leavechat", "outbox", "shared-list", "sharecard", "pcard"])
    func samplePageOpensOnceWithoutCallingTheService(_ id: String) async throws {
        var launch = MessagePicture.Launch()
        let real = launch.take(id, sample: false)
        let first = launch.take(id, sample: true)
        let repeated = launch.take(id, sample: true)
        #expect(real == nil && repeated == nil)
        let target = try #require(first)
        let (messages, service) = await connected()
        messages.applyDebugSample(page: id)
        let before = service.actions
        if let room = target.room {
            let chat = try await messages.open(room)
            defer { chat.close() }
            await chat.start(markingRead: false)
            for _ in 0..<100 where chat.messages.isEmpty { await Task.yield() }
            switch target {
            case .broadcast:
                #expect(chat.channelFollowers == 214 && chat.channelAccess?.canPost == false)
                #expect(chat.latestReactablePost?.id == "storm")
                #expect(chat.transcriptAlignment == .top)
            case .thread:
                #expect(chat.threadRoot == "$root" && chat.title == "general")
                #expect(chat.messages.first?.threadActivity?.count == 4)
                #expect(chat.messages.last?.body == "Always" && chat.transcriptAlignment == .bottom)
            case .leavechat:
                let members = await chat.loadMembers()
                #expect(LeaveChoice.candidates(members, own: chat.ownUserID).count == 2)
                #expect(await !LeaveChoice.confirm(chat: chat, messages: messages, selected: members.last?.id))
            case .pcard:
                let card = ChatPersonCard(id: MessagesModel.sampleID("dana_whitfield"), messages: messages, chat: chat, onBlocked: {})
                #expect(card.name == "Dana Whitfield" && card.group == "Trail Crew" && card.role == "Admin")
            case .openonce:
                #expect(chat.receiverStatus(for: MessagePicture.viewerMessage) == .unopened)
            case .disappear:
                await messages.changeTimer(.week, in: chat, forNewChats: true)
                #expect(chat.disappearing == .off)
            default: Issue.record("Unexpected chat target")
            }
        } else {
            if target == .outbox || target == .sharedList {
                messages.sampleDestination = target
                #expect(!messages.showsListNavigation)
                messages.sampleDestination = nil
                #expect(messages.showsListNavigation)
            }
            switch target {
            case .newmsg:
                #expect(NewMessageView.groupGuidance == "With more than 20 people, start a group instead.")
                #expect(messages.recentRecipients.map(\.displayName) == ["Dana Whitfield", "Priya Nair", "Sam Okafor", "Leo Marsh", "Ana Reyes"])
                #expect(await messages.startSelection(["dana_w"]) == "sample-dana")
            case .newchannel: #expect(messages.chats.first(where: { $0.isChannel })?.title == "Ana’s trail notes")
            case .camera:
                #expect(SceneArt.allScenes.contains(MessagePicture.scene))
                #expect(OncePenPalette.colors.count == 6 && OncePenPalette.widths.count == 2)
            case .outbox:
                let screen = MessageOutbox(outbox: Outbox(), close: {}, fixture: MessagePicture.queued)
                #expect(screen.items.map(\.state) == [.failed, .needsReview, .waiting, .waiting])
            case .sharedList: #expect(MessagePicture.packing == ["Stove and one canister", "Bear can", "Map and compass"])
            case .sharecard: #expect(target.room == nil)
            default: Issue.record("Missing sample chat")
            }
        }
        #expect(service.actions == before)
    }
    #endif

    #if canImport(UIKit)
    @Test func exportUsesTheSelectedPenAndWidth() throws {
        let size = CGSize(width: 100, height: 100)
        let data = try #require(UIGraphicsImageRenderer(size: size).image { context in
            PhotoOverlay.backdrop.platformColor.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }.pngData())
        let points = [CGPoint(x: 10, y: 50), CGPoint(x: 90, y: 50)]
        func draw(_ color: Color, _ width: CGFloat) -> Data {
            OnceComposeSheet.rasterize(data, strokes: [DrawingStroke(points: points, color: color, width: width)], canvasSize: size)
        }
        let thin = draw(Theme.light.highlightYellow.color, Space.s1)
        #expect(thin != draw(PhotoOverlay.ink.color, Space.s1))
        #expect(thin != draw(Theme.light.highlightYellow.color, Space.s2))
        #expect(OnceComposeSheet.rasterize(data, strokes: [], canvasSize: size) == data)
    }
    #endif
}

@MainActor
private final class SheetOutboxSource: OutboxSource {
    let outboxItems = [
        OutboxItem(id: "failed", module: .messages, title: "Bring skis", detail: "", state: .failed, canRetry: true, canCancel: true),
        OutboxItem(id: "pending", module: .messages, title: "Saturday", detail: "", state: .waiting)
    ]
    var actions: [String] = []
    func retryOutbox(_ id: String) async { actions.append("retry " + id) }
    func cancelOutbox(_ id: String) async { actions.append("cancel " + id) }
    func reviewOutbox(_ id: String) -> Bool { actions.append("review " + id); return true }
}

extension MessageSheetTests {
    @Test func outboxOnlyActsOnAnExplicitEligibleChoice() async throws {
        let queue = Outbox()
        let source = SheetOutboxSource()
        queue.register(source, for: .messages)
        let view = MessageOutbox(outbox: queue, close: {})
        let failed = try #require(view.items.first)
        let waiting = try #require(view.items.last)
        #expect(source.actions.isEmpty)
        await view.perform(waiting, retry: true)
        await view.perform(waiting, retry: false)
        #expect(source.actions.isEmpty)
        await view.perform(failed, retry: true)
        await view.perform(failed, retry: false)
        queue.reset()
        await view.perform(failed, retry: true)
        #expect(source.actions == ["retry failed", "cancel failed"])
    }

    @Test func listCommentsAndEditsStayOnTheChosenTask() async {
        let id = UUID()
        let row = ChatListPage.Row(id: id, title: "Stove", name: "Sam", detail: "Saturday", done: false)
        var edits: [UUID] = []
        var comments: [String] = []
        func page(_ editable: Bool) -> ChatListPage {
            ChatListPage(title: "Packing", detail: "Trail Crew", rows: [row], activity: [], people: ["Sam"],
                         editable: editable, close: {}, fullList: nil, toggle: { edits.append($0) },
                         comment: { task, text in
                guard task == id else { return false }
                comments.append(text)
                return true
            })
        }
        let viewer = page(false)
        let editor = page(true)
        #expect(edits.isEmpty && comments.isEmpty)
        await viewer.tick(id)
        await editor.tick(UUID())
        #expect(edits.isEmpty)
        await editor.tick(id)
        #expect(edits == [id])
        #expect(await !viewer.post(" ", to: id))
        #expect(await !editor.post("Gone", to: UUID()))
        #expect(await viewer.post("I’ll take it", to: id))
        #expect(comments == ["I’ll take it"])
    }
}

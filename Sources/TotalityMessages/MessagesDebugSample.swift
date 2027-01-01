#if DEBUG
import CryptoKit
import Foundation
import TotalityCore
import TotalityUI

enum MessagePicture: String, CaseIterable, Identifiable {
    case newmsg, newchannel, broadcast, thread, camera, openonce, disappear, leavechat, outbox, sharecard, pcard
    case sharedList = "shared-list"
    var id: String { rawValue }

    struct Launch {
        private var consumed = false

        mutating func take(_ page: String, sample: Bool) -> MessagePicture? {
            guard sample, !consumed, let picture = MessagePicture(rawValue: page) else { return nil }
            consumed = true
            return picture
        }
    }
    static let scene = "lake4"
    static let viewerID = "sample-lake"
    static var viewerMessage: ChatMessage {
        ChatMessage(id: viewerID, sender: MessagesModel.sampleID("dana_w"), body: "Photo",
                    isOwn: false, time: Date(), kind: .photo(width: 480, height: 336), viewOnce: true)
    }
    var room: String? {
        switch self {
        case .broadcast: "sample-ana-notes"
        case .thread: "sample-thread"
        case .leavechat: "sample-leave"
        case .disappear: "sample-disappear"
        case .openonce, .pcard: "sample-dana"
        default: nil
        }
    }
}

extension MessagesModel {
    nonisolated static func sampleID(_ handle: String) -> String { "@\(handle):\(MailDomain.name)" }
    nonisolated static let sampleOwn = "@sample:\(MailDomain.name)"

    private nonisolated static func sampleTime(_ daysAgo: Int, _ hour: Int, _ minute: Int) -> Date {
        let calendar = Calendar.current
        let day = calendar.date(byAdding: .day, value: -daysAgo, to: Date()) ?? Date()
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
    }

    /// Seeds the approved mockup's sample chats and requests in memory only.
    public func applyDebugSample(page: String? = nil) {
        skipsAutomaticLoad = true
        let yesterday = Self.sampleTime(1, 18, 5)
        chats = [
            ChatSummary(id: "sample-dana", title: "Dana Whitfield", lastMessage: "Trailhead at 7, bring layers", lastActivity: Self.sampleTime(0, 8, 52), unread: 2, otherPerson: nil),
            ChatSummary(id: "sample-priya", title: "Priya Nair", lastMessage: "Photos look great", lastActivity: Self.sampleTime(0, 8, 10), unread: 0, otherPerson: nil),
            ChatSummary(id: "sample-bookclub", title: "Book club", lastMessage: "Leo: Chapter 4 by Sunday", lastActivity: yesterday, unread: 0, isGroup: true),
            ChatSummary(id: "sample-sam", title: "Sam Okafor", lastMessage: "Voice message, 0:42", lastActivity: yesterday, unread: 0, otherPerson: nil),
            ChatSummary(id: "sample-ana-notes", title: "Ana’s trail notes", lastMessage: "Snowpack is up 14 inches", lastActivity: Self.sampleTime(4, 9, 0), unread: 0, isGroup: true, isChannel: true),
            ChatSummary(id: "sample-leo", title: "Leo Marsh", lastMessage: nil, lastActivity: Self.sampleTime(4, 9, 0), unread: 0, otherPerson: nil),
        ]
        samplePins = ["sample-priya"]
        updateDraftPreview("sample-leo", text: "see you at")
        messageRequests = [MessageRequest(username: "river_guide", sent: yesterday, preview: "Hi, I saw your post about the pass")]
        requests = [ChatSummary(id: "sample-moab", title: "Moab weekend", isRequest: true,
                                from: Self.sampleID("leo_marsh"), isGroup: true)]
        if page == "search" {
            chats.append(ChatSummary(id: "sample-gear", title: "gear, Trail Crew", isGroup: true))
        }
        people.applySample(["dana": "Dana", "sam": "Sam", "ana_reyes": "Ana Reyes", "dana_whitfield": "Dana Whitfield", "river_guide": "Leo Marsh", "dana_w": "Dana Whitfield", "leo_marsh": "Leo Marsh", "priya_n": "Priya Nair", "sam_okafor": "Sam Okafor"])
        reach = .followers
        keys = .backedUp
        blockList = SampleBlocks()
        refreshFailed = false
        phase = .ready
    }

    /// What the word "stove" finds in the sample.
    func sampleMatches(_ words: String) -> [MessageSearchResult] {
        guard words.localizedCaseInsensitiveContains("stove") else { return [] }
        let reference = DebugSampleAssets.homeDate
        func hit(_ id: Int, _ room: String, _ title: String, _ handle: String, _ snippet: String, _ days: Int) -> MessageSearchResult {
            MessageSearchResult(roomID: room, roomTitle: title, eventID: "$stove\(id)", senderName: Self.sampleID(handle),
                                snippet: snippet, timestamp: Calendar.current.date(byAdding: .day, value: -days, to: reference) ?? reference)
        }
        return [
            hit(1, "sample-sam", "Sam Okafor", "sam_okafor", "I have the spare stove", 1),
            hit(2, "sample-gear", "gear, Trail Crew", "priya_n", "Whose stove is this?", 23),
            hit(3, "sample-dana", "Dana Whitfield", "dana_w", "New stove came today", 75),
        ]
    }

    func sampleChat(_ id: String) -> ChatModel {
        let title = id == "sample-thread" || id == "sample-gchat" ? "general" : id == "sample-leave" ? "Book club" : chats.first { $0.id == id }?.title ?? "Dana Whitfield"
        let attached = DebugSampleAssets.page == "attached"
        let model = ChatModel(channel: SampleChannel(id: id, title: title, attached: attached), ownUserID: Self.sampleOwn, threadRoot: id == "sample-thread" ? "$root" : nil)
        if id == "sample-thread" || id == "sample-gchat" { model.manage(title: title) }
        let picture = DebugSampleAssets.picture("trail") ?? DebugSampleAssets.picture("pine1")
        model.sharedContent = SharedContentHooks(
            resolve: { _, _ in
                .card(SharedCardContent(authorName: "Leo Marsh", author: "leo_marsh", audience: "Friends",
                                        text: "Lake Blanche\n6.8 miles · 2,700 ft", thumbnail: picture, likes: 4, comments: 1))
            },
            revision: { [] }, open: { _, _ in nil }, openAuthor: { _ in }
        )
        if attached {
            model.delivery.applySample(["lake1", "pine1", "dusk1"].compactMap { DebugSampleAssets.picture($0) })
        }
        return model
    }

    /// The group channel in its mockup.
    nonisolated static func sampleChannelMessages() -> [ChatMessage] {
        func message(_ id: String, _ body: String, from: String?, _ minute: Int) -> ChatMessage {
            ChatMessage(id: id, sender: from.map(sampleID) ?? sampleOwn, body: body, isOwn: from == nil,
                        time: sampleTime(0, 8, minute), state: .sent, kind: .text, matrixEventID: "$" + id)
        }
        var first = message("c1", "Trailhead at 7, bring layers", from: "dana", 40)
        first.threadActivity = ThreadActivity(count: 4, latest: sampleTime(0, 8, 41))
        var permit = message("c2", "Backcountry permit", from: "dana", 42)
        permit.attachmentName = "Backcountry permit.pdf"
        var voice = message("c5", "", from: "sam", 46)
        voice.attachmentName = VoiceAttachmentMeta.makeFilename(
            duration: 42, waveform: (0..<40).map { 0.2 + 0.75 * abs(sin(Double($0) * 0.8) * cos(Double($0) * 0.31)) })
        return [first, permit, message("c3", "@Dana I’ll print two copies", from: nil, 44),
                message("c4", "I have the spare stove", from: "sam", 45), voice]
    }

    /// The conversation in the approved mockup.
    nonisolated static func sampleMessages(group: Bool, attached: Bool) -> [ChatMessage] {
        let dana = sampleID("dana_w")
        func message(_ id: String, _ body: String, own: Bool = false, at time: Date, from: String? = nil, state: ChatMessage.State = .sent,
                     seen: Bool = false, kind: ChatMessage.Kind = .text, reactions: [ChatReaction] = [], reply: ReplyPreview? = nil,
                     once: Bool = false, edited: Bool = false) -> ChatMessage {
            ChatMessage(id: id, sender: own ? sampleOwn : from ?? dana, body: body, isOwn: own, time: time, state: state, seen: seen, kind: kind,
                        reactions: reactions, replyTo: reply, viewOnce: once, matrixEventID: "$" + id, isEdited: edited)
        }
        if group {
            return [message("g1", "Chapter 4 by Sunday?", at: sampleTime(1, 17, 40), from: sampleID("leo_marsh")),
                    message("g2", "I’m in", own: true, at: sampleTime(1, 18, 5))]
        }
        if attached { return [message("a1", "Send me the maps?", at: sampleTime(0, 8, 50))] }
        var voice = message("m4", "", at: sampleTime(0, 8, 44))
        let wave = (0..<40).map { 0.2 + 0.75 * abs(sin(Double($0) * 0.8) * cos(Double($0) * 0.31)) }
        voice.attachmentName = VoiceAttachmentMeta.makeFilename(duration: 42, waveform: wave)
        let reply = message("m2", "Yes! Leo’s driving. I’ll bring the map", own: true, at: sampleTime(0, 8, 41),
                            reply: ReplyPreview(sender: dana, text: "Are we still on for Saturday?"))
        var read = message("m7", "On my way soon", own: true, at: sampleTime(0, 8, 54), seen: true)
        read.readAt = read.time
        read.sampleOfflineHint = true
        var document = message("p2", "Uintas route notes", at: Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: 12)) ?? sampleTime(13, 10, 0))
        document.attachmentName = "Uintas route notes.pdf"
        return [
            document,
            message("p1", "Gate code 4417, trailhead at 7", at: sampleTime(3, 9, 0)),
            message("m1", "Are we still on for Saturday?", at: sampleTime(0, 8, 40)),
            reply,
            message("m3", "totality://share/hiking/hike/6f1e6f0a-6d57-4a53-9a55-0d7d1f1f2a11?by=leo_marsh", at: sampleTime(0, 8, 43),
                    reactions: [ChatReaction(key: "❤️", count: 2, mine: true)]),
            voice,
            message("m5", "Trailhead at 7, bring layers", at: sampleTime(0, 8, 52), edited: true),
            message("m6", "Photo", at: sampleTime(0, 8, 53), kind: .photo(width: 1200, height: 840), once: true),
            read,
        ]
    }
}

private final class SampleBlocks: BlockList {
    private var blocked = ["dealfinder_8812", "ads@example.com"]
    func names() async throws -> [String] { blocked }
    func block(_ name: String, by account: String) async throws {}
    func extendFromMessages(_ name: String, by account: String) async throws {}
    func unblock(_ name: String) async throws { blocked.removeAll { $0 == name } }
}

/// A chat that lives only in a sample picture. Nothing it's given goes anywhere.
private final class SampleChannel: ChatChannel, @unchecked Sendable {
    let id: String
    let title: String
    let attached: Bool
    let composerStore: ComposerStore?

    init(id: String, title: String, attached: Bool) {
        self.id = id
        self.title = title
        self.attached = attached
        composerStore = attached ? ComposerStore(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent("sample-\(UUID().uuidString)"),
            storeKey: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        ) : nil
    }

    var isGroup: Bool { ["sample-bookclub", "sample-leave", "sample-thread", "sample-gchat", "sample-ana-notes"].contains(id) }
    var channelAccess: ChannelAccess? { id == "sample-ana-notes" ? ChannelAccess(level: ChannelPower.follower) : nil }
    var channelMembers: Int { channelAccess == nil ? 0 : 215 }
    var otherPerson: String? { isGroup ? nil : MessagesModel.sampleID("dana_w") }
    var extraPeople: [String] { [] }
    var photo: String? { nil }

    func observe(messages: @escaping @Sendable ([ChatMessage]) -> Void, typing: @escaping @Sendable ([String]) -> Void) async {
        let now = Date()
        if id == "sample-thread" {
            let leo = MessagesModel.sampleID("leo_marsh")
            let lines = [("Trailhead at 7, bring layers", MessagesModel.sampleID("dana_w")),
                         ("I can take three people", leo), ("Room for my skis?", MessagesModel.sampleOwn), ("Always", leo)]
            messages(lines.enumerated().map { index, line in
                let event = index == 0 ? "$root" : "$reply\(index)"
                var message = ChatMessage(id: event, sender: line.1, body: line.0, isOwn: line.1 == MessagesModel.sampleOwn,
                                          time: now.addingTimeInterval(Double(index - 4)), state: .sent, matrixEventID: event)
                if index > 0 { message.threadRoot = "$root" }
                else { message.threadActivity = ThreadActivity(count: 4, latest: now) }
                return message
            })
            return
        }
        if channelAccess != nil {
            let ana = MessagesModel.sampleID("ana_reyes")
            messages([
                ChatMessage(id: "snow", sender: ana, body: "Snowpack is up 14 inches since Tuesday. Stay off north faces until Thursday.",
                            isOwn: false, time: now, state: .sent, reactions: [.init(key: "👍", count: 41, mine: false), .init(key: "❤️", count: 12, mine: false)], matrixEventID: "$snow"),
                ChatMessage(id: "storm", sender: ana, body: "Photo", isOwn: false, time: now, state: .sent,
                            kind: .photo(width: 460, height: 300), reactions: [.init(key: "🎉", count: 8, mine: false)], matrixEventID: "$storm")
            ])
            return
        }
        messages(id == "sample-gchat" ? MessagesModel.sampleChannelMessages()
                 : MessagesModel.sampleMessages(group: isGroup, attached: attached))
    }
    func loadPins() async throws -> ChannelPins {
        let own = MessagesModel.sampleOwn
        let pins = isGroup || attached ? [] : try ["$p2", "$p1"].map { ChannelPins.Event.change(sender: own, body: try ChannelPins.body(target: $0, pinned: true)) }
        return ChannelPins(events: pins, creators: [own], manageLevel: 0, canManage: true, ordinaryChat: true)
    }
    func members() async throws -> [ChatMember] {
        if id == "sample-leave" {
            return [ChatMember(id: MessagesModel.sampleOwn, level: ChannelPower.owner),
                    ChatMember(id: MessagesModel.sampleID("leo_marsh"), level: 0),
                    ChatMember(id: MessagesModel.sampleID("priya_n"), level: 0)]
        }
        return [ChatMember(id: MessagesModel.sampleID("leo_marsh"), level: ChannelPower.admin),
         ChatMember(id: MessagesModel.sampleID("priya_n"), level: 0),
         ChatMember(id: MessagesModel.sampleID("sam_okafor"), level: 0),
         ChatMember(id: MessagesModel.sampleID("zoe"), level: 0),
         ChatMember(id: MessagesModel.sampleOwn, level: ChannelPower.owner)]
    }
    func observeDisappearing(_ onChange: @escaping @Sendable (DisappearingState) -> Void) async {
        // The timer sheet previews seven days locally while its chat stays off.
        let timerOff = isGroup || attached || id == "sample-disappear"
        onChange(DisappearingState(setting: timerOff ? .off : .week, since: Date().addingTimeInterval(-3_600 * 24 * 5)))
    }
    func loadEarlier() async {}
    func send(_ text: String, replyingTo: String?) async throws {}
    func sendPhoto(_ photo: OutgoingPhoto, replyingTo: String?) async throws {}
    func sendVideo(_ video: OutgoingVideo, replyingTo: String?) async throws {}
    func retry(_ message: String) async throws {}
    func toggleReaction(_ key: String, on message: String) async throws {}
    func delete(_ message: String) async throws {}
    func photo(_ message: String, thumbnail: Bool) async throws -> Data {
        guard message == "storm", let image = await DebugSampleAssets.picture("storm1") else { throw MessagesError.offline }
        return image
    }
    func video(_ message: String) async throws -> Data { throw MessagesError.offline }
    func rename(_ name: String?) async throws {}
    func setPhoto(_ photo: GroupPhoto?) async throws {}
    func setDisappearing(_ setting: Disappearing) async throws {}
    func markRead(share: Bool) async {}
    func setTyping(_ typing: Bool) async {}
    func close() {}
}
#endif

#if DEBUG && os(iOS)
import UIKit

/// A sample Add sheet must never read or save into the signed-in photo library.
@MainActor
final class SampleChatPhotos: PhotoChoosing {
    static let shared = SampleChatPhotos()
    let unavailableReason: String? = nil
    private let scenes = ["lake1", "pine1", "dusk1", "dawn1", "night1", "storm1"]
    let choices = (0..<6).map { ChoosablePhoto(id: UUID(), date: Date().addingTimeInterval(-Double($0)), isVideo: false) }
    func refreshChoices() async {}
    func thumbnail(of id: UUID) async -> CGImage? {
        guard let data = try? await photo(id) else { return nil }
        return UIImage(data: data)?.cgImage
    }
    func photo(_ id: UUID) async throws -> Data {
        guard let index = choices.firstIndex(where: { $0.id == id }),
              let data = DebugSampleAssets.picture(scenes[index]) else { throw MessagesError.offline }
        return data
    }
    func video(_ id: UUID) async throws -> URL { throw MessagesError.offline }
    func keep(_ media: [ChosenMedia]) async {}
}
#endif

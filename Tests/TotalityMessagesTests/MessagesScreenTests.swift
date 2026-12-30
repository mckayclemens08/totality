#if DEBUG
import Foundation
import SwiftUI
import Testing
import TotalityCore
import TotalityUI
@testable import TotalityMessages

@MainActor
@Suite struct MessagesScreenTests {
    private func sample(page: String? = nil) -> MessagesModel {
        let model = MessagesModel(account: { nil }, connector: nil)
        model.applyDebugSample(page: page)
        return model
    }

    @Test func savedListAndRequestsSurviveFailure() async throws {
        let model = sample()
        let arranged = ChatPlacement.arrange(model.filtered(""), pinned: model.samplePins, archived: [], muted: [])
        let rows = model.listOrder(arranged.main)
        #expect(rows.prefix(2).map(\.title) == ["Dana Whitfield", "Priya Nair"])
        #expect(model.samplePins == ["sample-priya"])
        model.markRefreshFailed()
        await model.connect()
        #expect(model.phase == .ready && model.refreshFailed && model.showsListSearch)
        #expect(model.chats.count == 6)
        #expect(model.messageRequests.first?.preview == "Hi, I saw your post about the pass")
        let group = try #require(model.requests.first)
        #expect(group.title == "Moab weekend")
        #expect(model.invitationLine(group) == "Leo added you to a group chat")
        #expect(model.keys == .backedUp && model.reach == .followers)
        let list = try #require(model.blockList)
        let blocked = try await list.names()
        #expect(blocked == ["dealfinder_8812", "ads@example.com"])
        try await list.unblock("ads@example.com")
        let remaining = try await list.names()
        #expect(remaining == ["dealfinder_8812"])
        model.applyEmptyReadyState()
        #expect(!model.showsListSearch)
    }

    @Test func largeTextExpandsConversationRows() throws {
        let model = sample()
        let chat = try #require(model.chats.first)
        @MainActor func height(_ size: DynamicTypeSize) throws -> CGFloat {
            let row = ChatRow(chat: chat, messages: model, inCard: true)
                .frame(width: 290).environment(\.dynamicTypeSize, size)
            let renderer = ImageRenderer(content: row)
            let image = try #require(renderer.cgImage)
            return CGFloat(image.height)
        }
        let regular = try height(.large)
        let large = try height(.accessibility5)
        #expect(large > regular * 2)
        // The bar is a safe-area inset at every size: the list only adds breathing room under it.
        #expect(MessagesHomeView.listEndMargin == Space.s6)
    }

    @Test func searchLoadsChannelAndRechecksAccess() async throws {
        let model = sample(page: "search")
        let search = MessageWordSearch()
        await search.run(.init(words: "stove", depth: 1, again: 0, chats: model.searchedChats), in: model)
        #expect(search.results.map(\.roomTitle) == ["Sam Okafor", "gear, Trail Crew", "Dana Whitfield"])
        let hit = try #require(search.results.first { $0.roomID == "sample-gear" })
        #expect(model.searchFace(for: hit) == nil)
        #expect(MessagesTime.result(hit.timestamp, now: model.searchDate) == hit.timestamp.formatted(.dateTime.month(.abbreviated).day()))
        #expect(model.showsListNavigation)
        model.openedChat = model.openSearchHit(hit)
        #expect(model.openedChat == hit.roomID && !model.showsListNavigation)
        model.openedChat = nil
        #expect(model.showsListNavigation)
        #expect(!model.searchCoverage.contains("further"))
        model.markRoomRemoved(hit.roomID)
        #expect(model.openSearchHit(hit) == nil)
    }

    @Test func chatResolvesHikeAndDocumentPin() async throws {
        let model = sample()
        let chat = try await model.open("sample-dana")
        defer { chat.close() }
        await chat.start(markingRead: false)
        for _ in 0..<100 where chat.pins.count < 2 { await Task.yield() }
        #expect(chat.offersVoiceCall && chat.transcriptAlignment == .bottom)
        #expect(chat.pins.map(\.isDocumentPin) == [false, true])
        #expect(chat.pins.last?.pinDetail(sender: "Dana Whitfield").hasPrefix("Doc, ") == true)
        let shared = try #require(chat.messages.compactMap { SharedContentLink.parse($0.body) }.first)
        #expect(shared.ref.kind == .hike)
        let hooks = try #require(chat.sharedContent)
        guard case .card(let card) = await hooks.resolve(shared.ref, shared.author) else {
            Issue.record("The shared hike did not resolve")
            return
        }
        #expect(card.text.hasPrefix("Lake Blanche"))
        #if os(iOS)
        #expect(card.thumbnail != nil)
        #endif
        let view = ChatView(model: chat, messages: model, onGone: {})
        #expect(view.keepsEncryptionVisible)
        let last = try #require(chat.messages.last)
        #expect(last.body == "On my way soon" && last.state == .sent)
        #expect(last.seen && last.readAt == last.time && last.sampleOfflineHint)
        #expect(chat.messages.dropLast().allSatisfy { !$0.seen })
        #expect(view.attachRows.map(\.id) == ["Camera", "Files", "Reader", "Task list", "Event"])
    }

    @Test func groupInfoUsesRosterPermissions() async throws {
        let model = sample()
        let chat = try await model.open("sample-bookclub")
        defer { chat.close() }
        let members = await chat.loadMembers()
        let own = try #require(model.userID)
        let permissions = ChatPermissions(isChannel: false, level: ChatRoster.level(of: own, in: members))
        #expect(members.count == 5)
        #expect(permissions.canRename && permissions.canManageAdmins && permissions.canAddPeople)
        #expect(!chat.offersVoiceCall)
    }

    @Test func eventSelectionStagesOnlyASafeCalendarCopy() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ComposerStore(directory: directory, storeKey: Data(UUID().uuidString.utf8))
        defer { try? store.revoke() }
        let delivery = ComposerDelivery(store: store)
        let event = ChatEventChoice(id: UUID(), title: "Trail, lunch\r\nATTENDEE:someone", start: Date(timeIntervalSince1970: 0),
                                    end: Date(timeIntervalSince1970: 0), allDay: true)
        #expect(event.attach(to: delivery))
        let reopened = ComposerDelivery(store: store)
        let item = try #require(reopened.sendableItems.first)
        #expect(item.name == "Event.ics")
        let text = String(decoding: try store.payload(item.id), as: UTF8.self)
        #expect(text.contains("DTSTART;VALUE=DATE:19700101\r\nDTEND;VALUE=DATE:19700102"))
        #expect(!text.contains("\nATTENDEE:") && !text.contains(event.id.uuidString))
        reopened.discard(item.id)
        #expect(reopened.sendableItems.isEmpty)
    }

    @Test func uploadShowsProgressAndRetryWithoutDuplicateFailure() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ComposerStore(directory: directory, storeKey: Data(UUID().uuidString.utf8))
        defer { try? store.revoke() }
        let delivery = ComposerDelivery(store: store)
        let chat = ChatModel(channel: FakeChannel(), delivery: delivery)
        defer { chat.close() }
        let view = ChatView(model: chat, messages: sample(), onGone: {})
        let pictures = [Data([1]), Data([2]), Data([3])]
        delivery.applySample(pictures)
        #expect(delivery.progress == 0.64 && delivery.items.last?.failure != nil)
        #expect(!view.offersAttachmentReview)
        #expect(ComposerStrip(model: chat, busy: true).failureDetail == nil)
        let restored = ChatModel(channel: FakeChannel(), delivery: ComposerDelivery(store: store))
        defer { restored.close() }
        #expect(ChatView(model: restored, messages: sample(), onGone: {}).offersAttachmentReview)
    }

    @Test func recordingAndReportPresentation() {
        let shape = VoiceRecordSheet.panelShape.path(in: CGRect(x: 0, y: 0, width: 390, height: 384))
        #expect(!shape.contains(CGPoint(x: 1, y: 1)))
        #expect(!shape.contains(CGPoint(x: 389, y: 1)))
        #expect(shape.contains(CGPoint(x: 1, y: 383)))
        let recorder = VoiceRecorder(permission: { false })
        defer { recorder.cancel() }
        recorder.applySample()
        #expect(VoiceMessageMath.format(recorder.elapsed) == "0:07")
        #expect(recorder.recordingBars.count == 72 && Set(recorder.recordingBars).count > 10)
        let target = ReportTargetKind.chat(name: "Book club")
        #expect(target.initialReason == .spam)
        #expect(ReportTargetKind.email(sender: "ads@example.com").initialReason == nil)
        #expect(target.title == "Report" && target.disclosure.contains("No messages"))
        #expect(ReportReason.harassment.label == "Harassment")
        #expect(ReportReason.violence.label == "Violence")
        #expect(ReportReason.nudity.label == "Sexual content")
    }

    #if os(iOS)
    @Test func chooserOpensSixPhotosIntoDraft() async throws {
        let library = SampleChatPhotos.shared
        #expect(library.choices.count == 6)
        let first = try #require(library.choices.first)
        let thumbnail = await library.thumbnail(of: first.id)
        #expect(thumbnail != nil)
        let bytes = try await library.photo(first.id)
        #expect(!bytes.isEmpty)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ComposerStore(directory: directory, storeKey: Data(UUID().uuidString.utf8))
        defer { try? store.revoke() }
        let chat = ChatModel(channel: FakeChannel(), delivery: ComposerDelivery(store: store))
        defer { chat.close() }
        chat.attachPhoto(bytes, type: "public.png")
        let draft = try #require(chat.delivery.sendableItems.first)
        let saved = try store.payload(draft.id)
        #expect(saved == bytes)
    }
    #endif
}
#endif

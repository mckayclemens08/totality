#if DEBUG
import Foundation
import Testing
import TotalityCore
@testable import TotalityMail

@MainActor
@Suite("Stage 4 — Mail lists")
struct MailListFlowTests {
    private func fixture(_ page: String? = nil) -> MailModel {
        let model = MailModel(store: SampleMailStore(now: Date(), pause: .zero))
        model.applyDebugListPage(page)
        return model
    }

    @Test func inboxPermitAndCombinedFilters() async throws {
        let model = fixture()
        #expect(model.conversations.map(\.subject) == [
            "Permit approved", "On its way", "Winter on the Wasatch front", "See you at 10", "Cabin dates"
        ])
        let times = model.conversations.map { MailRow.timestamp($0.latest.date, now: model.today) }
        let today = model.conversations.prefix(3).map { $0.latest.date.formatted(date: .omitted, time: .shortened) }
        #expect(times == today + ["Yesterday", "Yesterday"])
        model.toggleInboxFilter(.file)
        model.toggleInboxFilter(.unread)
        #expect(model.conversations.count == 1)
        let permit = try #require(model.conversations.first?.latest)
        #expect(permit.body.text.contains("December 26 to 29"))
        let file = try #require(permit.attachments.first)
        #expect(file.name == "permit.pdf")
        let bytes = await model.data(of: file)
        #expect(bytes?.starts(with: Data("%PDF".utf8)) == true)
        model.toggleInboxFilter(.starred)
        #expect(model.conversations.isEmpty)
    }

    @Test func cabinSearchIsLocalUntilAsked() async throws {
        let model = fixture("search")
        #expect(model.searchingMail && !model.showsInboxControls)
        #expect(model.query == "cabin")
        #expect(model.conversations.map(\.subject) == ["Cabin dates", "Your cabin receipt"])
        let receipt = try #require(model.conversations.last)
        #expect(model.listedConversation(receipt.id)?.latest.body.text == "$412")
        model.query = "Final hours"
        #expect(model.conversations.isEmpty)
        model.query = "CABIN"
        #expect(model.outsideSearch == nil)
        await model.searchOutside()
        #expect(model.outsideSearch?.query == "CABIN")
        model.closeListPage()
        model.applyDebugListPage("search")
        #expect(model.query.isEmpty && !model.searchingMail && model.outsideSearch == nil)
        #expect(model.conversations.count == 5)
    }

    @Test func selectionPillsAndRangeUseVisibleMail() async {
        let model = fixture("select")
        #expect(!model.showsInboxControls)
        #expect(model.selectionTitle == "2 selected")
        #expect(model.selected.map(\.subject) == ["Permit approved", "On its way"])
        #expect(model.conversations.count == 4)
        let original = model.selected
        await model.perform(.archive, on: model.selected)
        #expect(!model.isSelecting && model.conversations.count == 3)
        await model.undoLast()
        model.applyDebugListPage("select")
        #expect(!model.isSelecting)
        guard original.count == 2 else { return }
        model.selectRange(from: original[1].id, through: original[0].id, addingTo: [])
        #expect(model.selected == original)
        model.toggle(original[0])
        #expect(model.selectionTitle == "1 selected")
        await model.perform(.move(.archive), on: model.selected)
        #expect(model.conversations.count == 4)
        model.beginSelecting(original[0])
        await model.perform(.trash, on: model.selected)
        model.place = .folder(.trash)
        #expect(model.conversations.map(\.subject).contains("Permit approved"))
    }

    @Test func bulkReadAndStarActions() async {
        let model = fixture("select")
        let ids = model.selection
        for action in [MailAction.markRead, .markUnread, .star, .unstar] {
            model.beginSelecting()
            model.selection = ids
            await model.perform(action, on: model.selected)
            let rows = model.conversations.filter { ids.contains($0.id) }
            #expect(rows.count == 2)
            if action == .markRead || action == .markUnread {
                #expect(rows.allSatisfy { $0.isUnread == (action == .markUnread) })
            } else {
                #expect(rows.allSatisfy { $0.isStarred == (action == .star) })
            }
        }
    }

    @Test func trashConfirmationRespectsRestoresAndArrivals() async throws {
        let model = fixture("trash")
        #expect(!model.showsInboxControls)
        let pending = model.conversations
        let sale = try #require(pending.first)
        #expect(sale.subject == "Final hours" && sale.latest.marks.trashedAt != nil)
        await model.perform(.move(.inbox), on: pending)
        model.closeListPage()
        model.applyDebugListPage("trash")
        #expect(model.place == .inbox && model.showsInboxControls)
        let other = try #require(model.conversations.first)
        await model.perform(.trash, on: [other])
        model.place = .folder(.trash)
        await model.deleteTrashed(pending)
        #expect(model.conversations.map(\.id) == [other.id])
        #expect(model.mailbox.conversation(sale.id, in: .inbox) != nil)
        await model.deleteTrashed(model.conversations)
        #expect(model.conversations.isEmpty)
    }

    @Test func savedInboxKeepsSearchAndRepairDuringRefreshProblems() async {
        for failed in [true, false] {
            let model = MailModel(store: SampleMailStore(now: Date(), pause: .zero))
            model.applyDebugSavedInbox(failed: failed)
            await model.refresh()
            let notes = MailMailboxNotes(model: model, refresher: Refresher())
            #expect(model.phase == .ready && model.showsMailTools)
            #expect(model.checkFailed == failed)
            #expect(model.isOffline == !failed)
            #expect(notes.showsRepair && notes.failures.isEmpty && !notes.showsOffline)
            let ids = model.conversations.map(\.id)
            #expect(ids.count == 5)
            if failed {
                await model.retryMailbox()
                model.applyDebugSavedInbox(failed: true)
                #expect(!model.checkFailed && notes.showsRepair)
                #expect(model.conversations.map(\.id) == ids)
            }
        }
    }

    @Test func firstInboxHasNoSearchOrFilters() {
        let model = MailModel(store: SampleMailStore(now: Date(), pause: .zero))
        model.applyDebugMailboxState(.ready)
        #expect(!model.showsMailTools)
        #expect(MailWording.empty(model.place).title == "Your inbox is empty")
        #expect(MailWording.empty(model.place).detail == nil)
    }

    @Test func debugMailboxStatesSurviveAutomaticRefresh() async {
        for state in [MailModel.Phase.ready, .loading(nil), .failed] {
            let model = MailModel(store: SampleMailStore(now: Date(), pause: .zero))
            model.applyDebugMailboxState(state)
            await model.showStored()
            await model.warmForHome()
            await model.refresh()
            #expect(model.phase == state && model.conversations.isEmpty)
            if state == .failed {
                await model.retryMailbox()
                #expect(model.phase == .ready)
            }
        }
    }
}
#endif

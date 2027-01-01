import Foundation
import Testing
import TotalityCore
@testable import TotalityTasks

@Suite struct Stage7DatabaseViewsTests {
    private func defaults() -> UserDefaults {
        let name = "stage7-views-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func oldViewsMoveSealedWithNoPlainCopy() async throws {
        let store = Stage2RulesStore(), defaults = defaults(), doc = UUID()
        let book = DatabaseRulesBook(store: store, rootKey: try ContentRootKey.generate())
        let old = [DBView(name: "Needs watering"), DBView(name: "Secret beds")]
        let key = "database.views.mckay.\(doc.uuidString)"
        defaults.set(try JSONEncoder().encode(old), forKey: key)

        #expect(DatabasePersonal.load(doc, account: "mckay", book: book, defaults: defaults).views == old)
        await DatabasePersonal.moveOld(into: book, account: "mckay", defaults: defaults)

        #expect(defaults.data(forKey: key) == nil)
        #expect(book.peek(doc)?.views == old)
        let sealed = try store.names().compactMap { try store.read($0) }
        #expect(!sealed.isEmpty && !sealed.contains { String(decoding: $0, as: UTF8.self).contains("Secret beds") })
        // Saving rules afterwards keeps them.
        try await book.save(DatabaseRulesRecord())
        #expect(book.peek(doc)?.views == old)
    }

    @Test func oneAccountsViewsStayItsOwn() throws {
        let defaults = defaults(), doc = UUID()
        defaults.set(try JSONEncoder().encode([DBView(name: "Mine")]), forKey: "database.views.one.\(doc.uuidString)")
        #expect(DatabasePersonal.load(doc, account: "two", book: nil, defaults: defaults).views.isEmpty)
        #expect(DatabasePersonal.load(doc, account: nil, book: nil, defaults: defaults).views.isEmpty)
    }

    @Test func deletingSticksAndTheNewestPlaceWins() {
        let view = DBView(name: "Board", layout: .board)
        var one = DatabasePersonal()
        one.keep(views: [view], now: Date(timeIntervalSince1970: 1))
        var other = one
        other.keep(views: [], now: Date(timeIntervalSince1970: 2))
        other.last = .init(current: view, savedID: view.id, asEditor: false, edited: false, at: Date(timeIntervalSince1970: 2))
        #expect(DatabasePersonal.merged(one, other).views.isEmpty)
        #expect(DatabasePersonal.merged(other, one).views.isEmpty)
        #expect(DatabasePersonal.merged(one, other).last?.current == view)
    }

    @MainActor @Test func opensOnTheLastViewButNotAnEditorsAfterDemotion() {
        let property = DBProperty(name: "Name", kind: .text)
        var mine = DatabasePersonal()
        var seen = DBView(name: "Budget", layout: .calendar)
        seen.filters = [DBFilter(property: property.id, op: .contains, value: "x")]
        mine.last = .init(current: seen, savedID: seen.id, asEditor: true, edited: true, at: Date())
        #expect(DatabaseDocView.openingView(canEdit: true, shared: [], mine: mine, properties: [property]).0 == seen)
        #expect(DatabaseDocView.openingView(canEdit: false, shared: [], mine: mine, properties: [property]).0.name == "All rows")
    }

    @Test func filtersReadAsSentencesAndUndatedRowsAreListed() {
        let status = DBProperty(name: "Status", kind: .select, options: ["Done"])
        let who = DBProperty(name: "Who", kind: .person)
        let date = DBProperty(name: "Date", kind: .date)
        let both = [status, who]
        #expect(DBFilter(property: status.id, op: .isNot, value: "Done").sentence(both) == "Status is not Done")
        #expect(DBFilter(property: who.id, op: .is).sentence(both) == "Who is anyone")
        let dated = DBRow(order: 1, values: [date.id.uuidString: "2026-03-14"])
        let bare = DBRow(order: 2, values: [:])
        #expect(DatabaseQuery.undated([dated, bare], by: [nil, date]) == [bare])
    }
}

#if DEBUG
@Suite struct Stage7DatabaseSampleTests {
    @Test func theSampleDatabaseBuilds() throws {
        let replay = GroupDocReplay.replay(try DatabaseSample.gardenHistory(), owner: "mckay")
        let state = DatabaseState.build(history: replay.sanitizedHistory)
        #expect(state.isComplete && state.title == "Garden plan" && state.rows.count == 5)
    }
}
#endif

@MainActor @Suite struct RowPageTests {
    @Test func onlySavedRowsMoveTheTitleOutOfTheFields() {
        let name = DBProperty(name: "Name", kind: .text)
        let bed = DBProperty(name: "Bed", kind: .text)
        let status = DBProperty(name: "Status", kind: .select)
        let fields = [status, name, bed]
        let row = DBRow(order: 1, values: [name.id.uuidString: "Tomatoes"])
        for isNew in [true, false] {
            let editor = DatabaseRowEditor(row: row, databaseTitle: "Garden plan", properties: fields,
                                           members: [], canEdit: true, isNew: isNew) { _ in true }
            #expect(editor.nameProperty == (isNew ? nil : name))
            #expect(editor.properties == (isNew ? fields : [status, bed]))
        }
    }

    @Test func answerPencilIsAMenuActionOnlyWhenAllowed() throws {
        var form = DBForm(title: "Volunteer sign-up", fields: [])
        var answered = false
        let actions = DatabaseFormsSheet.answerActions(for: form, canRespond: true) { answered = true }
        let pencil = try #require(actions.first)
        #expect(pencil.systemImage == "square.and.pencil")
        pencil.action()
        #expect(answered)
        #expect(DatabaseFormsSheet.answerActions(for: form, canRespond: false, answer: {}).isEmpty)
        form.accepting = false
        #expect(DatabaseFormsSheet.answerActions(for: form, canRespond: true, answer: {}).isEmpty)
    }
}

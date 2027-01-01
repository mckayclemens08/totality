import Foundation
import SwiftUI
import Testing
import TotalityCore
@testable import TotalityTasks

@Suite struct Stage7DatabaseFormsTests {
    private let name = DBProperty(name: "Name", kind: .text)
    private let status = DBProperty(name: "Status", kind: .select, options: ["Thirsty", "Planted", "Done", "To sow", "Ready", "Dead"])
    private let who = DBProperty(name: "Who", kind: .person)
    private let done = DBProperty(name: "Tools", kind: .checkbox)
    private var schema: DBSchema { DBSchema(title: "Garden", properties: [name, status, who, done], views: []) }

    private func history(_ posts: [DatabasePost]) throws -> SharedRoomHistory {
        var events: [SharedRoomEvent] = [.roles(["mckay": 100])]
        for (index, post) in posts.enumerated() {
            events.append(.post(id: "p\(index)", sender: "mckay", date: .now, body: try post.encoded()))
        }
        return SharedRoomHistory(events: events, members: [SharedRoomMember(username: "mckay", role: .owner)], isEncrypted: true)
    }

    @Test func editingQuestionsKeepsAtLeastOneAndNoFilledInValueForAnAskedOne() {
        var form = DBForm.starter(schema)
        #expect(form.fields == [DBForm.Field(property: name.id, required: true)])
        form.defaults[status.id.uuidString] = "Done"
        form.add(status.id)
        form.add(status.id)
        #expect(form.fields.count == 2 && form.defaults.isEmpty)
        form.move(status.id, by: -1)
        form.move(status.id, by: -1)
        #expect(form.fields.map(\.property) == [status.id, name.id])
        form.toggleRequired(status.id)
        #expect(form.fields[0].required)
        form.remove(status.id)
        form.remove(name.id)
        #expect(form.fields.map(\.property) == [name.id])
    }

    @Test func closedRequiredAndOutsideAnswersAreHeldToTheForm() {
        var form = DBForm.starter(schema)
        #expect(form.row(from: [:], id: UUID(), order: 1, schema: schema) == nil)
        let long = String(repeating: "x", count: DBLimits.value + 1)
        #expect(form.row(from: [name.id.uuidString: long], id: UUID(), order: 1, schema: schema) == nil)
        // An answer can't write a property the form doesn't ask about.
        let stray = PublicFormAnswer(id: UUID(), answers: [name.id: "A", status.id: "Done"], sentAt: .now)
        #expect(form.publicRow(stray, order: 1, schema: schema) == nil)
        form.accepting = false
        #expect(form.listLine(questions: 1, linkAccepting: true, answers: 2) == "Closed · 2 answers")
        form.accepting = true
        #expect(form.listLine(questions: 1, linkAccepting: true, answers: 14) == "Link on · 14 answers")
        #expect(form.listLine(questions: 1, linkAccepting: false, answers: 1) == "Link paused · 1 answer")
        #expect(form.listLine(questions: 1, linkAccepting: nil, answers: 0) == "No answers yet")
        #expect(form.listLine(questions: 0, linkAccepting: true, answers: 3) == "Paused, no questions yet")
    }

    @Test func theSameAnswerTwiceMakesOneRowAndSaysWhoSentIt() throws {
        let doc = UUID(), form = DBForm.starter(schema), id = UUID()
        let answer = DatabasePost(kind: .dbResponse, docID: doc, rowID: id, formID: form.id, values: [name.id.uuidString: "Sam"])
        let state = DatabaseState.build(history: try history([DatabasePost(kind: .doc, docID: doc, schema: schema),
                                                              DatabasePost(kind: .dbForm, docID: doc, form: form), answer, answer]))
        #expect(state.rows.map(\.id) == [id])
        #expect(state.responders[id]?.by == "mckay" && state.responseCount(form) == 1)
    }

    @Test func thePublicPageLeavesPeopleOut() throws {
        let doc = UUID()
        let row = DBRow(order: 1, values: [name.id.uuidString: "Kale", who.id.uuidString: "leo", done.id.uuidString: "true"])
        let state = DatabaseState.build(history: try history([DatabasePost(kind: .doc, docID: doc, schema: schema),
                                                              DatabasePost(kind: .dbRows, docID: doc, rows: [row])]))
        #expect(state.publicText() == "Kale\nTools: Yes")
    }

    @Test func theSpreadsheetKeepsCommasNewlinesAndAccents() throws {
        let doc = UUID()
        let row = DBRow(order: 1, values: [name.id.uuidString: "Crème, brûlée\n日本"])
        let state = DatabaseState.build(history: try history([DatabasePost(kind: .doc, docID: doc, schema: schema),
                                                              DatabasePost(kind: .dbRows, docID: doc, rows: [row])]))
        let data = DatabaseSpreadsheet(title: "Garden", text: state.csv()).data
        #expect(data.starts(with: [0xEF, 0xBB, 0xBF]))
        #expect(String(decoding: data.dropFirst(3), as: UTF8.self) == "Name,Status,Who,Tools\n\"Crème, brûlée\n日本\",,,\n")
    }

    @Test func aSavedViewSaysWhatItKeeps() {
        var view = DBView(name: "Needs watering", layout: .table)
        view.filters = [DBFilter(property: status.id, op: .isNot, value: "Done")]
        view.sort = DBSort(property: name.id, ascending: true)
        view.groupBy = status.id
        #expect(view.savedSummary(schema.properties) == "Table · Status is not Done · Name ↑ · Grouped by Status")
    }

    @Test func aChoiceKeepsItsColor() {
        #expect(status.tintIndex("Thirsty") == 0 && status.tintIndex("Ready") == 4 && status.tintIndex("Dead") == 0)
        #expect(status.tintIndex("Gone") == nil && name.tintIndex("Kale") == nil)
    }

    @Test func aRunSaysWhatLetItHappen() {
        var run = DBAutomationRun(id: UUID(), rule: UUID(), row: UUID(), rowTitle: "Kale", date: .now, change: "",
                                  post: "Kale is ready.", status: .posted)
        #expect(run.ranLine(channel: "garden").title == "Posted to #garden: Kale is ready.")
        #expect(run.ranLine(channel: "garden").detail.hasPrefix("You approved"))
        run.status = .declined
        #expect(run.ranLine(channel: "garden").title.hasPrefix("Not posted"))
    }
}

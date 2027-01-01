import Foundation
import Testing
import TotalityCore
@testable import TotalityTasks

private let title = DBProperty(name: "Title", kind: .text)
private let status = DBProperty(name: "Status", kind: .select, options: ["Planned", "In progress", "Done"])
private let start = DBProperty(name: "Start", kind: .date)
private let due = DBProperty(name: "Due", kind: .date)
private let owner = DBProperty(name: "Owner", kind: .person)
private let assets = DBProperty(name: "Assets", kind: .number)
private let approved = DBProperty(name: "Approved", kind: .checkbox)
private let props = [title, status, start, due, owner, assets, approved]

private func row(_ name: String, _ order: Double, status s: String? = nil, start st: String? = nil, due d: String? = nil,
                 owner o: String? = nil, assets a: String? = nil, approved ok: Bool = false) -> DBRow {
    var values = [title.id.uuidString: name]
    if let s { values[status.id.uuidString] = s }
    if let st { values[start.id.uuidString] = st }
    if let d { values[due.id.uuidString] = d }
    if let o { values[owner.id.uuidString] = o }
    if let a { values[assets.id.uuidString] = a }
    if ok { values[approved.id.uuidString] = "true" }
    return DBRow(order: order, values: values)
}

private let tracker = [
    row("Press kit", 1, status: "Done", start: "2026-12-10", due: "2026-12-14", owner: "ana", assets: "6", approved: true),
    row("Launch film", 2, status: "In progress", start: "2026-12-14", due: "2026-12-16", owner: "jordan", assets: "4"),
    row("Store listing", 3, status: "In progress", due: "2026-12-17", owner: "priya"),
    row("Partner email", 4, status: "Planned", due: "2026-12-21", owner: "sam"),
    row("Photo selects", 5, status: "Planned", owner: "ana"),
]

private func names(_ rows: [DBRow]) -> [String] { rows.map { $0.value(title) ?? "" } }

@Suite struct DatabaseQueryTests {
    @Test func filtersMatchAllOrAny() {
        var view = DBView(name: "Due by Friday", filters: [
            DBFilter(property: status.id, op: .isNot, value: "Done"),
            DBFilter(property: due.id, op: .onOrBefore, value: "2026-12-18"),
        ])
        #expect(names(DatabaseQuery.rows(tracker, view: view, properties: props)) == ["Launch film", "Store listing"])
        view.matchAll = false
        #expect(DatabaseQuery.rows(tracker, view: view, properties: props).count == 5)
    }

    @Test func eachKindFilters() {
        func only(_ filter: DBFilter) -> [String] {
            names(DatabaseQuery.rows(tracker, view: DBView(name: "x", filters: [filter]), properties: props))
        }
        #expect(only(DBFilter(property: title.id, op: .contains, value: "LIST")) == ["Store listing"])
        #expect(only(DBFilter(property: due.id, op: .isEmpty)) == ["Photo selects"])
        #expect(only(DBFilter(property: due.id, op: .onOrAfter, value: "2026-12-17")) == ["Store listing", "Partner email"])
        #expect(only(DBFilter(property: assets.id, op: .greaterThan, value: "5")) == ["Press kit"])
        #expect(only(DBFilter(property: assets.id, op: .is, value: "4.0")) == ["Launch film"])
        #expect(only(DBFilter(property: approved.id, op: .isChecked)) == ["Press kit"])
        #expect(only(DBFilter(property: owner.id, op: .is, value: "ANA")) == ["Press kit", "Photo selects"])
        // Nothing typed yet hides nothing; a filter on a removed property is ignored.
        #expect(only(DBFilter(property: title.id, op: .contains, value: " ")).count == 5)
        #expect(only(DBFilter(property: UUID(), op: .is, value: "x")).count == 5)
    }

    @Test func sortingKeepsEmptyValuesLast() {
        let byDue = DBView(name: "x", sort: DBSort(property: due.id, ascending: false))
        #expect(names(DatabaseQuery.rows(tracker, view: byDue, properties: props)).last == "Photo selects")
        #expect(names(DatabaseQuery.rows(tracker, view: byDue, properties: props)).first == "Partner email")
        let byStatus = DBView(name: "x", sort: DBSort(property: status.id))
        #expect(names(DatabaseQuery.rows(tracker, view: byStatus, properties: props)) ==
            ["Partner email", "Photo selects", "Launch film", "Store listing", "Press kit"])
        let byAssets = DBView(name: "x", sort: DBSort(property: assets.id))
        #expect(names(DatabaseQuery.rows(tracker, view: byAssets, properties: props)).prefix(2) == ["Launch film", "Press kit"])
    }

    @Test func groupsFollowSelectOrderAndHideEmpty() {
        var view = DBView(name: "x", groupBy: status.id)
        let all = DatabaseQuery.groups(tracker, view: view, properties: props)
        #expect(all.map(\.key) == ["Planned", "In progress", "Done"])
        view.filters = [DBFilter(property: status.id, op: .isNot, value: "Done")]
        let open = DatabaseQuery.rows(tracker, view: view, properties: props)
        #expect(DatabaseQuery.groups(open, view: view, properties: props).map(\.key) == ["Planned", "In progress", "Done"])
        view.hideEmptyGroups = true
        #expect(DatabaseQuery.groups(open, view: view, properties: props).map(\.key) == ["Planned", "In progress"])
        let byOwner = DatabaseQuery.groups(tracker, view: DBView(name: "x", groupBy: owner.id), properties: props)
        #expect(byOwner.map(\.key) == ["ana", "jordan", "priya", "sam"])
        #expect(byOwner[0].rows.count == 2)
    }

    @Test func calendarAndTimelinePlaceRowsByDate() {
        let days = DatabaseQuery.byDay(tracker, property: due)
        #expect(names(days["2026-12-16"] ?? []) == ["Launch film"])
        #expect(days.count == 4)
        let spans = DatabaseQuery.spans(tracker, start: start, end: due)
        #expect(spans.map { $0.row.value(title) } == ["Press kit", "Launch film", "Store listing", "Partner email"])
        #expect(spans[0].start == "2026-12-10" && spans[0].end == "2026-12-14")
        #expect(spans[2].start == "2026-12-17" && spans[2].end == "2026-12-17")
        let backwards = DatabaseQuery.spans([row("Oops", 1, start: "2026-12-20", due: "2026-12-18")], start: start, end: due)
        #expect(backwards[0].start == "2026-12-18" && backwards[0].end == "2026-12-20")
        #expect(DBDay.parse("2026-13-01") == nil && DBDay.parse("12/16/2026") == nil)
    }

    @Test func choicesReadOnlyOnSave() {
        #expect(DBProperty.options(" Planned, In progress ,, Done, Done ,") == ["Planned", "In progress", "Done"])
    }

    @Test func viewSummaryAndDroppedProperties() {
        let view = DBView(name: "x", filters: [DBFilter(property: status.id, op: .isNot, value: "Done"),
                                               DBFilter(property: due.id, op: .isEmpty)],
                          sort: DBSort(property: due.id), groupBy: owner.id)
        #expect(view.summary(props) == "2 filters · Due first · By owner")
        let trimmed = view.droppingMissing([title, status])
        #expect(trimmed.filters.count == 1 && trimmed.sort == nil && trimmed.groupBy == nil)
    }
}

@Suite struct DatabaseStateTests {
    let docID = UUID()

    func history(_ posts: [DatabasePost], sender: String = "mckay") throws -> SharedRoomHistory {
        SharedRoomHistory(events: try posts.enumerated().map { .post(id: "e\($0.offset)", sender: sender, date: .now, body: try $0.element.encoded()) },
                          members: [], isEncrypted: true)
    }

    @Test func rowsViewsAndSchemaReplayInOrder() throws {
        var schema = DBSchema.starter(title: "Launch tracker")
        let a = DBRow(order: 1, values: [schema.properties[0].id.uuidString: "Press kit"])
        var b = DBRow(order: 2, values: [schema.properties[0].id.uuidString: "Launch film"])
        let view = DBView(name: "Due by Friday", layout: .calendar)
        let opening = DatabasePost(kind: .doc, docID: docID, schema: schema)
        b.values[schema.properties[0].id.uuidString] = "Launch film v2"
        schema.title = "Launch tracker 2"
        let state = DatabaseState.build(history: try history([
            opening,
            DatabasePost(kind: .dbRow, docID: docID, row: a),
            DatabasePost(kind: .dbRow, docID: docID, row: DBRow(id: b.id, order: 2)),
            DatabasePost(kind: .dbRow, docID: docID, row: b),
            DatabasePost(kind: .dbView, docID: docID, view: view),
            DatabasePost(kind: .dbSchema, docID: docID, schema: DBSchema(title: schema.title, properties: schema.properties, views: [])),
            DatabasePost(kind: .dbRemoveRow, docID: docID, rowID: a.id),
            DatabasePost(kind: .dbRow, docID: UUID(), row: DBRow(order: 9)),
        ]))
        #expect(state.title == "Launch tracker 2")
        #expect(state.rows == [b])
        // A schema change keeps the views: they change one at a time.
        #expect(state.schema?.views.map(\.name) == ["All rows", "Due by Friday"])
        #expect(state.refused == 1)

        var echoed = state
        echoed.apply(DatabasePost(kind: .dbRemoveView, docID: docID, viewID: view.id))
        #expect(echoed.schema?.views.count == 1)
        #expect(echoed.rows == state.rows)

        let rebuilt = DatabaseState.build(history: try history(state.snapshot()))
        #expect(rebuilt.rows == state.rows && rebuilt.schema == state.schema)
    }

    @Test func oversizedOrMalformedPostsAreRefused() throws {
        let schema = DBSchema.starter(title: "T")
        var big = DBRow(order: 1)
        big.values[schema.properties[0].id.uuidString] = String(repeating: "x", count: DBLimits.value + 1)
        #expect(throws: (any Error).self) { try DatabasePost(kind: .dbRow, docID: docID, row: big).encoded() }
        var dupes = schema
        dupes.properties.append(dupes.properties[0])
        #expect(throws: (any Error).self) { try DatabasePost(kind: .doc, docID: docID, schema: dupes).encoded() }
        #expect(DatabasePost.decode(#"{"v":2,"kind":"dbRow","docID":"\#(docID.uuidString)"}"#) == nil)
        var badKey = DBRow(order: 1)
        badKey.values["not-a-uuid"] = "x"
        #expect(throws: (any Error).self) { try DatabasePost(kind: .dbRow, docID: docID, row: badKey).encoded() }
    }

    @Test func aLargeDatabaseSnapshotsInPostsThatFit() throws {
        let schema = DBSchema.starter(title: "Big")
        var state = DatabaseState.build(history: try history([DatabasePost(kind: .doc, docID: docID, schema: schema)]))
        for index in 0..<600 {
            state.apply(DatabasePost(kind: .dbRow, docID: docID, row: DBRow(order: Double(index), values: [
                schema.properties[0].id.uuidString: "Row \(index) " + String(repeating: "words ", count: 40),
            ])))
        }
        let posts = state.snapshot()
        #expect(posts.count > 1)
        #expect(posts.first?.kind == .snapshot && posts.dropFirst().allSatisfy { $0.kind == .dbRows })
        let bodies = try posts.map { try $0.encoded() }
        #expect(bodies.allSatisfy { $0.utf8.count <= DatabasePost.maxBytes })
        let rebuilt = DatabaseState.build(history: try history(posts))
        #expect(rebuilt.rows == state.rows)

        // Someone who has read everything loses nothing when a copy stops after its first part, or was made
        // before a later change; someone with a gap takes it.
        let own = [DatabasePost(kind: .doc, docID: docID, schema: schema)] + state.rows.map { DatabasePost(kind: .dbRow, docID: docID, row: $0) }
        #expect(DatabaseState.build(history: try history(own + posts.prefix(1))).rows == state.rows)
        let gone = DatabasePost(kind: .dbRemoveRow, docID: docID, rowID: state.rows[0].id)
        #expect(DatabaseState.build(history: try history(own + [gone] + posts)).rows.count == 599)
        let gapped = SharedRoomHistory(events: [.unreadable(id: "gone", sender: "ana", date: .now)] + (try history(posts)).events,
                                       members: [], isEncrypted: true)
        #expect(DatabaseState.build(history: gapped).rows == state.rows)
        // Half a copy removes nothing, and once caught up, a copy made for someone else changes nothing.
        let gap = SharedRoomEvent.unreadable(id: "gone", sender: "ana", date: .now)
        let ownEvents = try history(own).events, copyEvents = try history(posts).events
        func read(_ events: [SharedRoomEvent]) -> [DBRow] {
            DatabaseState.build(history: SharedRoomHistory(events: events, members: [], isEncrypted: true)).rows
        }
        #expect(read(ownEvents + [gap, copyEvents[1]]).count == 600)
        let added = DatabasePost(kind: .dbRow, docID: docID, row: DBRow(order: 900, values: [:]))
        let caughtUp = [gap] + copyEvents + (try history([added])).events.filter { if case .roles = $0 { false } else { true } }
        #expect(read(caughtUp).count == 601)
        #expect(read(caughtUp + copyEvents).count == 601)
        // A button's change to a row deleted meanwhile doesn't bring it back.
        var edit = DatabasePost(kind: .dbRows, docID: docID, rows: [state.rows[0]])
        edit.editsOnly = true
        #expect(DatabaseState.build(history: try history(own + [gone, edit])).rows.count == 599)

        var tooLong = DBRow(order: 1)
        for _ in 0..<(DBLimits.rowText / DBLimits.value + 1) { tooLong.values[UUID().uuidString] = String(repeating: "x", count: DBLimits.value) }
        #expect(throws: (any Error).self) { try DatabasePost(kind: .dbRow, docID: docID, row: tooLong).encoded() }
        var dupes = schema
        dupes.properties[1].options = ["Done", "Done"]
        #expect(throws: (any Error).self) { try DatabasePost(kind: .dbSchema, docID: docID, schema: dupes).encoded() }
    }

    @Test func aCopysPartsMustAgreeHowManyThereAre() {
        let id = UUID()
        var tracker = CopyTracker()
        #expect(tracker.take(CopyPart(id: id, part: 3, of: 3)) == .partial)
        #expect(tracker.take(CopyPart(id: id, part: 1, of: 2)) == .partial)
        #expect(tracker.take(CopyPart(id: id, part: 1, of: 3)) == .partial)
        #expect(tracker.take(CopyPart(id: id, part: 2, of: 3)) == .whole)
    }

    @Test("A copy counts only once it's whole, whatever else is posted meanwhile")
    func copiesArePutTogetherToOneSide() throws {
        let schema = DBSchema(title: "T", properties: [title], views: [])
        let rows = (0..<4).map { DBRow(order: Double($0), values: [title.id.uuidString: "Row \($0)"]) }
        let gap = SharedRoomEvent.unreadable(id: "gone", sender: "ana", date: .now)
        func copy(_ id: UUID, _ rows: [DBRow]) -> [DatabasePost] {
            var one = DatabasePost(kind: .snapshot, docID: docID, schema: schema, rows: Array(rows.prefix(1)))
            var two = DatabasePost(kind: .dbRows, docID: docID, rows: Array(rows.dropFirst()))
            two.copied = true
            one.copy = CopyPart(id: id, part: 1, of: 2)
            two.copy = CopyPart(id: id, part: 2, of: 2)
            return [one, two]
        }
        func read(_ posts: [DatabasePost]) throws -> DatabaseState {
            DatabaseState.build(history: SharedRoomHistory(events: [gap] + (try history(posts)).events, members: [], isEncrypted: true))
        }
        let a = copy(UUID(), rows), b = copy(UUID(), rows)
        // Someone who has only half of it has no database yet.
        #expect(try !read([a[0]]).isComplete)
        #expect(try read([a[0]]).rows.isEmpty)
        // Two people answered at once, and one answer never finished.
        #expect(try read([a[0], b[0], a[1]]).rows == rows)
        // A button changed a row still on its way.
        var changed = rows[2]
        changed.values[title.id.uuidString] = "Changed"
        var edit = DatabasePost(kind: .dbRows, docID: docID, rows: [changed])
        edit.editsOnly = true
        #expect(names(try read([a[0], edit, a[1]]).rows) == ["Row 0", "Row 1", "Changed", "Row 3"])

        // At the limit, a row the copy no longer has makes room for the one that took its place.
        let full = (0..<DBLimits.rows).map { DBRow(order: Double($0), values: [:]) }
        let doc = DatabasePost(kind: .doc, docID: docID, schema: schema)
        let all = stride(from: 0, to: full.count, by: 200).map { DatabasePost(kind: .dbRows, docID: docID, rows: Array(full[$0..<min($0 + 200, full.count)])) }
        let next = Array(full.dropLast()) + [DBRow(order: 9000, values: [:])]
        var newest = DatabaseState()
        newest.docID = docID
        newest.schema = schema
        newest.rows = next
        let copied = try history(newest.snapshot()).events.filter { if case .roles = $0 { false } else { true } }
        let events = try history([doc] + all).events + [gap] + copied
        let caughtUp = DatabaseState.build(history: SharedRoomHistory(events: events, members: [], isEncrypted: true))
        #expect(caughtUp.rows.map(\.id) == next.map(\.id))
    }

    @Test func csvEscapesAndNeutralisesFormulas() throws {
        let schema = DBSchema(title: "T", properties: [title, assets], views: [])
        var state = DatabaseState.build(history: try history([DatabasePost(kind: .doc, docID: docID, schema: schema)]))
        state.apply(DatabasePost(kind: .dbRow, docID: docID, row: DBRow(order: 1, values: [title.id.uuidString: "=HYPERLINK(\"x\")", assets.id.uuidString: "3"])))
        state.apply(DatabasePost(kind: .dbRow, docID: docID, row: DBRow(order: 2, values: [title.id.uuidString: "Kit, \"v2\""])))
        #expect(state.csv() == "Title,Assets\n\"'=HYPERLINK(\"\"x\"\")\",3\n\"Kit, \"\"v2\"\"\",\n")
    }

    @Test func hostPreviewSnapshotAndExport() async throws {
        let host = DatabaseGroupDocHost()
        let made = try await host.initialPayloads(title: "  Launch tracker ", from: nil)
        #expect(made.payloads.count == 1)
        let body = try DatabasePost(kind: .dbRow, docID: made.docID, row: DBRow(order: 1)).encoded()
        let replay = GroupDocReplay.replay(SharedRoomHistory.reading(
            timeline: [.post(id: "e1", sender: "mckay", date: .now, body: made.payloads[0]),
                       .post(id: "e2", sender: "mckay", date: .now, body: body)],
            creators: ["mckay"], members: [SharedRoomMember(username: "mckay", level: 100)], reachedStart: true
        ), expectedDocID: made.docID, owner: "mckay")
        let preview = host.preview(room: "!r:usetotality.com", replay: replay)
        #expect(preview.title == "Launch tracker" && preview.excerpt == "1 row" && preview.isComplete)
        #expect(try host.snapshotPayloads(room: "", replay: replay).count == 1)
        #expect(host.export(room: "", replay: replay)?.fileExtension == "csv")
    }
}

/// Two people in one database room: what an editor, a commenter and a viewer can change.
@Suite struct DatabaseTwoUserTests {
    @Test func onlyEditorsChangeRowsAndOnlyAdminsStartIt() async throws {
        let host = DatabaseGroupDocHost()
        let made = try await host.initialPayloads(title: "Launch tracker", from: nil)
        let docID = made.docID
        let schema = try #require(DatabasePost.decode(made.payloads[0])?.schema)
        func add(_ name: String) throws -> String {
            try DatabasePost(kind: .dbRow, docID: docID, row: DBRow(order: 1, values: [schema.properties[0].id.uuidString: name])).encoded()
        }
        func replay(_ timeline: [SharedRoomEvent], ana level: Int) -> DatabaseState {
            let history = SharedRoomHistory.reading(
                timeline: [.roles(["mckay": 100, "ana": level])] + timeline, creators: ["mckay"],
                members: [SharedRoomMember(username: "mckay", level: 100), SharedRoomMember(username: "ana", level: level)],
                reachedStart: true
            )
            return DatabaseState.build(history: GroupDocReplay.replay(history, expectedDocID: docID, owner: "mckay").sanitizedHistory)
        }
        let opening = SharedRoomEvent.post(id: "e1", sender: "mckay", date: .now, body: made.payloads[0])
        let anaRow = SharedRoomEvent.post(id: "e2", sender: "ana", date: .now, body: try add("From Ana"))

        #expect(replay([opening, anaRow], ana: 50).rows.count == 1, "an editor adds rows")
        #expect(replay([opening, anaRow], ana: 25).rows.isEmpty, "a commenter can't")
        #expect(replay([opening, anaRow], ana: 0).rows.isEmpty, "a viewer can't")

        // An editor can't start a database or replace it from scratch; that's the Admin's opening post.
        let anaOpening = SharedRoomEvent.post(id: "e0", sender: "ana", date: .now, body: made.payloads[0])
        #expect(!replay([anaOpening, anaRow], ana: 50).isComplete)

        // A row for another database, even from the owner, isn't taken.
        let other = try DatabasePost(kind: .dbRow, docID: UUID(), row: DBRow(order: 1)).encoded()
        #expect(replay([opening, .post(id: "e3", sender: "mckay", date: .now, body: other)], ana: 50).rows.isEmpty)
    }
}

@Suite struct DatabaseFormTests {
    let docID = UUID()

    func events(_ posts: [(DatabasePost, String)]) throws -> SharedRoomHistory {
        SharedRoomHistory(events: try posts.enumerated().map {
            .post(id: "e\($0.offset)", sender: $0.element.1, date: .now, body: try $0.element.0.encoded())
        }, members: [], isEncrypted: true)
    }

    @Test func responsesBecomeRowsWithDefaultsAndOnlyTheFormsFields() throws {
        let schema = DBSchema.starter(title: "Launch tracker")
        let title = try #require(schema.properties.first { $0.name == "Title" })
        let status = try #require(schema.properties.first { $0.kind == .select })
        let owner = try #require(schema.properties.first { $0.kind == .person })
        let form = DBForm(title: "Submit launch work", fields: [.init(property: title.id, required: true), .init(property: owner.id, required: false)],
                          defaults: [status.id.uuidString: status.options[0]])
        let row1 = UUID(), row2 = UUID(), row3 = UUID()
        let state = DatabaseState.build(history: try events([
            (DatabasePost(kind: .doc, docID: docID, schema: schema), "ana"),
            (DatabasePost(kind: .dbForm, docID: docID, form: form), "ana"),
            // A status the form doesn't ask for is dropped; the default wins.
            (DatabasePost(kind: .dbResponse, docID: docID, rowID: row1, formID: form.id,
                          values: [title.id.uuidString: "Partner email", status.id.uuidString: status.options.last!]), "sam"),
            // Missing the required title: refused.
            (DatabasePost(kind: .dbResponse, docID: docID, rowID: row2, formID: form.id, values: [owner.id.uuidString: "sam"]), "sam"),
            // A response can't replace a row that exists.
            (DatabasePost(kind: .dbResponse, docID: docID, rowID: row1, formID: form.id, values: [title.id.uuidString: "Hijack"]), "lee"),
            (DatabasePost(kind: .dbResponse, docID: docID, rowID: row3, formID: UUID(), values: [title.id.uuidString: "No form"]), "lee"),
        ]))
        #expect(state.forms == [form])
        #expect(state.rows.count == 1)
        let row = try #require(state.rows.first)
        #expect(row.id == row1)
        #expect(row.value(title) == "Partner email")
        #expect(row.value(status) == status.options[0])
        #expect(state.responders[row1] == DBResponseMark(form: form.id, by: "sam"))
        #expect(state.responseCount(form) == 1)
        #expect(state.refused == 3)
    }

    @Test func aClosedFormTakesNoResponsesAndSnapshotsKeepForms() throws {
        let schema = DBSchema.starter(title: "Launch tracker")
        let title = try #require(schema.titleProperty)
        var form = DBForm(title: "Submit", fields: [.init(property: title.id, required: true)])
        form.accepting = false
        let state = DatabaseState.build(history: try events([
            (DatabasePost(kind: .doc, docID: docID, schema: schema), "ana"),
            (DatabasePost(kind: .dbForm, docID: docID, form: form), "ana"),
            (DatabasePost(kind: .dbResponse, docID: docID, rowID: UUID(), formID: form.id, values: [title.id.uuidString: "Late"]), "sam"),
        ]))
        #expect(state.rows.isEmpty)
        let copy = DatabaseState.build(history: try events(state.snapshot().map { ($0, "ana") }))
        #expect(copy.forms == [form])
    }

    @Test func closedFormImportsWaitingAnswerOnceWithoutReplacingEdits() throws {
        let schema = DBSchema.starter(title: "Launch tracker")
        let title = try #require(schema.titleProperty)
        let form = DBForm(title: "Submit", fields: [.init(property: title.id, required: true)], accepting: false)
        let answer = PublicFormAnswer(id: UUID(), answers: [title.id: "Partner email"], sentAt: .now)
        var row = try #require(form.publicRow(answer, order: 1, schema: schema))
        let imported = DatabasePost(kind: .dbRow, docID: docID, row: row, formID: form.id)
        row.values[title.id.uuidString] = "Partner email sent"
        let state = DatabaseState.build(history: try events([
            (DatabasePost(kind: .doc, docID: docID, schema: schema), "ana"),
            (DatabasePost(kind: .dbForm, docID: docID, form: form), "ana"),
            (imported, "ana"),
            (DatabasePost(kind: .dbRow, docID: docID, row: row), "ana"),
            (imported, "ana"),
        ]))
        #expect(state.rows == [row])
        #expect(state.rows.first?.id == answer.id)
        #expect(state.responseCount(form) == 1)
    }

    @Test func waitingAnswerRequiresEverySubmittedQuestionToSurvive() throws {
        var schema = DBSchema.starter(title: "Launch tracker")
        let title = try #require(schema.titleProperty)
        let owner = try #require(schema.properties.first { $0.kind == .person })
        var form = DBForm(title: "Submit", fields: [.init(property: title.id, required: true)])
        let answer = PublicFormAnswer(id: UUID(), answers: [title.id: "Partner email", owner.id: "Ana"], sentAt: .now)
        #expect(form.publicRow(answer, order: 1, schema: schema) == nil)
        form.fields.append(.init(property: owner.id, required: false))
        #expect(form.publicRow(answer, order: 1, schema: schema) != nil)
        schema.properties.removeAll { $0.id == owner.id }
        #expect(form.publicRow(answer, order: 1, schema: schema) == nil)
    }

    @MainActor @Test func personalViewsRequireTheirOriginalAccount() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let views = [DBView(name: "My launches")]
        let data = try JSONEncoder().encode(views)
        defaults.set(data, forKey: "database.views.\(docID.uuidString)")
        defaults.set(data, forKey: DatabaseDocView.personalKey(docID, account: "ana"))
        #expect(DatabaseDocView.loadPersonal(docID, account: "ana", defaults: defaults) == views)
        #expect(DatabaseDocView.loadPersonal(docID, account: "sam", defaults: defaults).isEmpty)
        #expect(DatabaseDocView.loadPersonal(docID, account: nil, defaults: defaults).isEmpty)
    }

    @MainActor @Test func oldPersonalViewsMoveToTheFirstAccountOnly() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let views = [DBView(name: "My launches")]
        defaults.set(try JSONEncoder().encode(views), forKey: "database.views.\(docID.uuidString)")
        #expect(DatabaseDocView.loadPersonal(docID, account: "ana", defaults: defaults) == views)
        #expect(defaults.data(forKey: "database.views.\(docID.uuidString)") == nil)
        #expect(DatabaseDocView.loadPersonal(docID, account: "sam", defaults: defaults).isEmpty)
    }

    @Test func formsNeedValidFieldsAndDefaultsOnlyForHiddenProperties() throws {
        let schema = DBSchema.starter(title: "Launch tracker")
        let title = try #require(schema.titleProperty)
        #expect(DBForm(title: "Empty", fields: []).isValid(in: schema) == false)
        #expect(DBForm(title: "Clash", fields: [.init(property: title.id, required: true)],
                       defaults: [title.id.uuidString: "x"]).isValid(in: schema) == false)
        let form = DBForm(title: "Ok", fields: [.init(property: title.id, required: true)])
        #expect(form.missing([:], schema: schema) == [title.name])
    }
}

/// A commenter answers a form; only editors make one; a viewer can do neither.
@Suite struct DatabaseFormTwoUserTests {
    @Test func commentersRespondButOnlyEditorsMakeForms() async throws {
        let host = DatabaseGroupDocHost()
        let made = try await host.initialPayloads(title: "Launch tracker", from: nil)
        let docID = made.docID
        let schema = try #require(DatabasePost.decode(made.payloads[0])?.schema)
        let title = try #require(schema.titleProperty)
        let form = DBForm(title: "Submit", fields: [.init(property: title.id, required: true)])
        func replay(_ timeline: [SharedRoomEvent], ana level: Int) -> DatabaseState {
            let history = SharedRoomHistory.reading(
                timeline: [.roles(["mckay": 100, "ana": level])] + timeline, creators: ["mckay"],
                members: [SharedRoomMember(username: "mckay", level: 100), SharedRoomMember(username: "ana", level: level)],
                reachedStart: true
            )
            return DatabaseState.build(history: GroupDocReplay.replay(history, expectedDocID: docID, owner: "mckay").sanitizedHistory)
        }
        let opening = SharedRoomEvent.post(id: "e1", sender: "mckay", date: .now, body: made.payloads[0])
        let mckayForm = SharedRoomEvent.post(id: "e2", sender: "mckay", date: .now,
                                             body: try DatabasePost(kind: .dbForm, docID: docID, form: form).encoded())
        let anaForm = SharedRoomEvent.post(id: "e3", sender: "ana", date: .now,
                                           body: try DatabasePost(kind: .dbForm, docID: docID, form: DBForm(title: "Mine", fields: form.fields)).encoded())
        let anaResponse = SharedRoomEvent.post(id: "e4", sender: "ana", date: .now, body: try DatabasePost(
            kind: .dbResponse, docID: docID, rowID: UUID(), formID: form.id, values: [title.id.uuidString: "Partner email"]).encoded())

        let commenter = replay([opening, mckayForm, anaForm, anaResponse], ana: 25)
        #expect(commenter.forms.map(\.title) == ["Submit"], "a commenter can't make a form")
        #expect(commenter.rows.count == 1 && commenter.responders.values.contains { $0.by == "ana" }, "a commenter can respond")
        #expect(replay([opening, mckayForm, anaResponse], ana: 0).rows.isEmpty, "a viewer can't respond")
    }
}

@MainActor @Suite(ScratchFolder()) struct DatabaseAutomationTests {
    func setup() throws -> (DBSchema, DBProperty, DBProperty, DBAutomation, DatabaseAutomations) {
        let schema = DBSchema.starter(title: "Launch tracker")
        let title = try #require(schema.titleProperty)
        let status = try #require(schema.properties.first { $0.kind == .select })
        let rule = DBAutomation(name: "Announce", docID: UUID(), property: status.id, value: status.options.last!,
                                channelRoom: "!c:usetotality.com", channelName: "general", template: "{\(title.name)} is done.")
        let store = DatabaseAutomations(folder: ScratchFolder.root.appending(path: UUID().uuidString))
        store.open(owner: "owner-1")
        return (schema, title, status, rule, store)
    }

    @Test func onlyRowsThatChangeToTheValueDraftAPostAndNothingPostsUnapproved() throws {
        let (schema, title, status, rule, store) = try setup()
        let done = status.options.last!, first = status.options.first!
        let a = DBRow(order: 1, values: [title.id.uuidString: "Press kit", status.id.uuidString: first])
        let b = DBRow(order: 2, values: [title.id.uuidString: "Already done", status.id.uuidString: done])
        store.save(rule, rows: [a, b])
        var a2 = a; a2.values[status.id.uuidString] = done
        let c = DBRow(order: 3, values: [title.id.uuidString: "New and done", status.id.uuidString: done])
        store.observe(docID: rule.docID, rows: [a2, b, c], properties: schema.properties)
        #expect(store.runs.count == 1)
        let run = try #require(store.runs.first)
        #expect(run.post == "Press kit is done." && run.status == .waiting)
        // Seeing the same state again drafts nothing more.
        store.observe(docID: rule.docID, rows: [a2, b, c], properties: schema.properties)
        #expect(store.runs.count == 1)
        store.decline(run)
        #expect(store.runs.first?.status == .declined)
    }

    @Test func approvingPostsOnceAndAFailureSaysNothingWent() async throws {
        let (schema, title, status, rule, store) = try setup()
        let row = DBRow(order: 1, values: [title.id.uuidString: "Press kit", status.id.uuidString: status.options.first!])
        store.save(rule, rows: [row])
        var done = row; done.values[status.id.uuidString] = rule.value
        store.observe(docID: rule.docID, rows: [done], properties: schema.properties)
        let run = try #require(store.runs.first)
        var posted: [String] = []
        DatabaseAutomationHooks.shared.post = { text, _ in posted.append(text) }
        await store.approve(run)
        await store.approve(run)
        #expect(posted == ["Press kit is done."] && store.runs.first?.status == .posted)

        DatabaseAutomationHooks.shared.post = { _, _ in throw SharedRoomError.notAllowed }
        var later = done; later.values[status.id.uuidString] = status.options.first!
        store.observe(docID: rule.docID, rows: [later], properties: schema.properties)
        store.observe(docID: rule.docID, rows: [done], properties: schema.properties)
        let second = try #require(store.runs.first)
        await store.approve(second)
        #expect(store.runs.first?.status == .failed)
        DatabaseAutomationHooks.shared.post = nil
    }

    @Test func aScheduleDraftsOneRunAndSaysWhenItWasMissed() throws {
        let (schema, _, status, base, store) = try setup()
        let options = status.options, calendar = Calendar.current
        var rule = base
        rule.trigger = .schedule
        rule.template = "{Summary}"
        rule.schedule = DBSchedule(weekday: 2, hour: 8, minute: 0)
        // Friday, December 18, 2026.
        let friday = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 12)))
        let monday = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 8)))
        #expect(rule.schedule?.next(after: friday) == monday)
        let rows = [options[0], options[1], options[0]].enumerated().map {
            DBRow(order: Double($0.offset), values: [status.id.uuidString: $0.element])
        }
        store.save(rule, rows: rows, now: friday)
        store.observe(docID: rule.docID, rows: rows, properties: schema.properties, now: monday.addingTimeInterval(-60))
        #expect(store.runs.isEmpty)
        store.observe(docID: rule.docID, rows: rows, properties: schema.properties, now: monday.addingTimeInterval(2))
        #expect(store.runs.count == 1 && store.runs.first?.missed == nil)
        #expect(store.runs.first?.post == "2 \(options[0]) · 1 \(options[1])")
        // Two weeks away: one run is offered, for the latest time, with the rows as they are now.
        let later = monday.addingTimeInterval(15 * 86_400)
        store.observe(docID: rule.docID, rows: Array(rows.prefix(1)), properties: schema.properties, now: later)
        #expect(store.runs.count == 1 && store.runs.first?.post == "1 \(options[0])")
        #expect(store.runs.first?.missed == rule.schedule?.latest(before: later))
        #expect(store.scheduledRuns(for: rule.docID).count == 1)
        store.decline(try #require(store.runs.first))
        store.observe(docID: rule.docID, rows: rows, properties: schema.properties, now: later.addingTimeInterval(60))
        #expect(store.scheduledRuns(for: rule.docID).isEmpty && store.runs.count == 1)
    }

    @Test func aScheduleTurnedBackOnDoesNotCountTimeItWasOff() throws {
        let (schema, _, _, base, store) = try setup()
        var rule = base
        rule.trigger = .schedule
        rule.schedule = DBSchedule(weekday: nil, hour: 8, minute: 0)
        let start = Date()
        store.save(rule, rows: [], now: start)
        store.setEnabled(rule, false, now: start)
        let later = start.addingTimeInterval(10 * 86_400)
        store.observe(docID: rule.docID, rows: [], properties: schema.properties, now: later)
        store.setEnabled(rule, true, now: later)
        store.observe(docID: rule.docID, rows: [], properties: schema.properties, now: later.addingTimeInterval(1))
        #expect(store.runs.isEmpty)
    }

    @Test func aButtonChangesOnlyItsRowsAndDraftsNothing() throws {
        let (schema, _, status, base, store) = try setup()
        var rule = base
        rule.trigger = .button
        rule.changeTo = status.options[0]
        let done = DBRow(order: 1, values: [status.id.uuidString: rule.value])
        let other = DBRow(order: 2, values: [status.id.uuidString: status.options[1]])
        #expect(rule.buttonChanges([done, other]).map(\.id) == [done.id])
        #expect(rule.buttonChanges([done, other]).first?.values[status.id.uuidString] == status.options[0])
        store.save(rule, rows: [other])
        store.observe(docID: rule.docID, rows: [done, other], properties: schema.properties)
        #expect(store.runs.isEmpty)
        #expect(base.buttonChanges([done]).isEmpty, "only a button changes rows")
    }

    @Test func rulesSavedBeforeSchedulesStillOpen() throws {
        let old = #"{"id":"6F1E2B54-0B1C-4B7E-9E0E-0B4B5B1B7A10","name":"A","docID":"6F1E2B54-0B1C-4B7E-9E0E-0B4B5B1B7A11","property":"6F1E2B54-0B1C-4B7E-9E0E-0B4B5B1B7A12","value":"Done","channelRoom":"!c","channelName":"c","template":"x","enabled":true}"#
        #expect(try JSONDecoder().decode(DBAutomation.self, from: Data(old.utf8)).trigger == .rowChange)
    }

    @Test func rulesStayPerAccountAndEraseOnSignOut() throws {
        let (_, _, _, rule, store) = try setup()
        store.save(rule, rows: [])
        store.close()
        store.open(owner: "owner-1")
        let loaded = try #require(store.rules.first)
        #expect(store.rules.count == 1)
        #expect(loaded.id == rule.id)
        #expect(loaded.name == rule.name)
        #expect(loaded.updatedAt != nil)
        #expect(loaded.executionDevice == "this iPhone")
        store.erase(owner: "owner-1")
        store.open(owner: "owner-1")
        #expect(store.rules.isEmpty)
    }
}

@Suite struct DatabaseLayoutTests {
    @Test func aBoardHasAColumnForEveryChoiceAndOneForRowsWithout() throws {
        let schema = DBSchema.starter(title: "T")
        let status = try #require(schema.properties.first { $0.kind == .select })
        let rows = [DBRow(order: 1, values: [status.id.uuidString: status.options[1]]), DBRow(order: 2)]
        let all = DatabaseQuery.board(rows, by: status, hidesEmpty: false)
        #expect(all.map(\.key) == status.options.map(Optional.some) + [nil])
        #expect(all[1].rows.map(\.id) == [rows[0].id] && all.last?.rows.map(\.id) == [rows[1].id])
        #expect(DatabaseQuery.board(rows, by: status, hidesEmpty: true).count == 2)
    }

    @Test func aLayoutFromANewerVersionStillOpens() throws {
        let view = DBView(name: "V", layout: .board)
        let text = String(decoding: try JSONEncoder().encode(view), as: UTF8.self)
        #expect(try JSONDecoder().decode(DBView.self, from: Data(text.utf8)).layout == .board)
        let newer = text.replacingOccurrences(of: "\"board\"", with: "\"map\"")
        #expect(try JSONDecoder().decode(DBView.self, from: Data(newer.utf8)).layout == .gallery)
    }
}

@MainActor @Suite(ScratchFolder()) struct DatabaseReviewFixTests {
    @Test func aSnapshotWithTwoSpellingsOfOneRowDoesNotCrash() throws {
        let schema = DBSchema.starter(title: "T")
        let id = UUID()
        let form = UUID()
        let post = DatabasePost(kind: .snapshot, docID: UUID(), schema: schema, rows: [],
                                responders: [id.uuidString: DBResponseMark(form: form, by: "a"),
                                             id.uuidString.lowercased(): DBResponseMark(form: form, by: "b")])
        let state = DatabaseState.build(history: SharedRoomHistory(
            events: [.post(id: "e0", sender: "ana", date: .now, body: try post.encoded())], members: [], isEncrypted: true))
        #expect(state.responders.count <= 1)
    }

    @Test func localEditsKeepFormOrder() throws {
        let schema = DBSchema.starter(title: "T")
        let title = try #require(schema.titleProperty)
        let docID = UUID()
        let forms = ["A", "B", "C"].map { DBForm(title: $0, fields: [.init(property: title.id, required: true)]) }
        var state = DatabaseState.build(history: SharedRoomHistory(events: try ([DatabasePost(kind: .doc, docID: docID, schema: schema)]
            + forms.map { DatabasePost(kind: .dbForm, docID: docID, form: $0) }).enumerated().map {
                .post(id: "e\($0.offset)", sender: "ana", date: .now, body: try $0.element.encoded())
            }, members: [], isEncrypted: true))
        state.apply(DatabasePost(kind: .dbRow, docID: docID, row: DBRow(order: 1)))
        state.apply(DatabasePost(kind: .dbRow, docID: docID, row: DBRow(order: 2)))
        #expect(state.forms.map(\.title) == ["A", "B", "C"])
    }

    @Test func placeholdersFillInOnePass() throws {
        let schema = DBSchema.starter(title: "T")
        let title = try #require(schema.titleProperty)
        let owner = try #require(schema.properties.first { $0.kind == .person })
        let rule = DBAutomation(name: "x", docID: UUID(), property: UUID(), value: "", channelRoom: "!c", channelName: "c",
                                template: "{\(title.name)} by {\(owner.name)} {Nope}")
        let row = DBRow(order: 1, values: [title.id.uuidString: "Ship {\(owner.name)}", owner.id.uuidString: "sam"])
        #expect(rule.draft(for: row, properties: schema.properties) == "Ship {\(owner.name)} by @sam {Nope}")
    }

    @Test func turningARuleOffAndOnStillFiresAndWaitingRunsAreKept() throws {
        let schema = DBSchema.starter(title: "T")
        let title = try #require(schema.titleProperty)
        let status = try #require(schema.properties.first { $0.kind == .select })
        let rule = DBAutomation(name: "x", docID: UUID(), property: status.id, value: status.options.last!,
                                channelRoom: "!c", channelName: "c", template: "{\(title.name)} done")
        let store = DatabaseAutomations(folder: ScratchFolder.root.appending(path: UUID().uuidString))
        store.open(owner: "o")
        let row = DBRow(order: 1, values: [title.id.uuidString: "Kit", status.id.uuidString: status.options.first!])
        store.save(rule, rows: [row])
        store.setEnabled(rule, false)
        store.setEnabled(rule, true)
        var done = row
        done.values[status.id.uuidString] = rule.value
        store.observe(docID: rule.docID, rows: [done], properties: schema.properties)
        #expect(store.runs.count == 1)
        for index in 0..<(DatabaseAutomations.historyLimit + 5) {
            var back = done; back.values[status.id.uuidString] = status.options.first!
            store.observe(docID: rule.docID, rows: [back], properties: schema.properties)
            store.observe(docID: rule.docID, rows: [done], properties: schema.properties)
            if index % 2 == 0, let latest = store.runs.first { store.decline(latest) }
        }
        #expect(store.runs.filter { $0.status == .waiting }.count > DatabaseAutomations.historyLimit / 2)
        #expect(store.runs.filter { $0.status != .waiting }.count <= DatabaseAutomations.historyLimit)
    }
}

@MainActor @Test func deletingLastPersonalViewNeverSelectsAnEditorView() {
    let shared = DBView(name: "Review queue")
    let mine = DBView(name: "My rows")
    #expect(DatabaseDocView.firstView(canEdit: false, shared: [shared], personal: []) == nil)
    #expect(DatabaseDocView.firstView(canEdit: false, shared: [shared], personal: [mine]) == mine)
    #expect(DatabaseDocView.firstView(canEdit: true, shared: [shared], personal: []) == shared)
}

/// The views only a database's editors use (decision A16).
@Suite struct DatabaseEditorViewsTests {
    private let status = DBProperty(name: "Status", kind: .select, options: ["Thirsty", "Planted"])
    private let bed = DBProperty(name: "Bed", kind: .text)
    private let sown = DBProperty(name: "Sown", kind: .date)
    private let roomID = GroupDocKind.editorViewsID(for: UUID(), in: "!d:totality")

    private func opening(_ views: [DBView]) -> DatabasePost {
        DatabasePost(kind: .doc, docID: roomID, schema: DBSchema(title: "Views", properties: [], views: views))
    }

    private func replay(_ posts: [(DatabasePost, String)], ana level: Int = 50) throws -> GroupDocReplay {
        let events = try posts.enumerated().map { index, item in
            SharedRoomEvent.post(id: "e\(index)", sender: item.1, date: .now, body: try item.0.encoded())
        }
        let history = SharedRoomHistory.reading(
            timeline: [.roles(["mckay": 100, "ana": level])] + events, creators: ["mckay"],
            members: [SharedRoomMember(username: "mckay", level: 100), SharedRoomMember(username: "ana", level: level)],
            reachedStart: true
        )
        return GroupDocReplay.replay(history, expectedDocID: roomID, owner: "mckay")
    }

    @Test func aSecondOpeningNeverWipesTheViews() throws {
        let watering = DBView(name: "Needs watering"), sowing = DBView(name: "Spring sowing")
        let read = try replay([(opening([watering]), "mckay"),
                               (DatabasePost(kind: .dbView, docID: roomID, view: sowing), "ana"),
                               (opening([]), "mckay")])
        #expect(DatabaseState.build(history: read.sanitizedHistory).schema?.views == [watering, sowing])
    }

    @Test func onlyAnEditorsPostsChangeTheViews() throws {
        let watering = DBView(name: "Needs watering")
        let forged = [(opening([watering]), "mckay"),
                      (DatabasePost(kind: .dbRemoveView, docID: roomID, viewID: watering.id), "ana"),
                      (DatabasePost(kind: .dbView, docID: roomID, view: DBView(name: "Sneaked in")), "ana")]
        for level in [0, 25] {
            #expect(DatabaseState.build(history: try replay(forged, ana: level).sanitizedHistory).schema?.views == [watering])
        }
        #expect(DatabaseState.build(history: try replay(forged, ana: 50).sanitizedHistory).schema?.views.map(\.name) == ["Sneaked in"])
    }

    @Test func aNewEditorsCopyHoldsEveryView() async throws {
        let host = DatabaseViewsDocHost()
        #expect(host.docKind == .databaseViews)
        var moved = DBView(name: "All plants")
        moved.wasForEveryone = true
        let mine = DBView(name: "Needs watering")
        let read = try replay([(opening([moved]), "mckay"), (DatabasePost(kind: .dbView, docID: roomID, view: mine), "ana")])
        let payload = try #require(try host.snapshotPayloads(room: "", replay: read).first)
        let copy = try #require(DatabasePost.decode(payload))
        #expect(copy.docID == roomID)
        #expect(copy.schema?.views == [moved, mine])
        // It's never made from the docs list, and never exported.
        await #expect(throws: SharedRoomError.notAllowed) { _ = try await host.initialPayloads(title: "Views", from: nil) }
        #expect(host.export(room: "", replay: read) == nil)
    }

    @Test @MainActor func aViewLostWhenTwoPhonesStartTheRoomIsSentAgainBeforeItsOriginalGoes() throws {
        func older(_ name: String) -> DBView {
            var view = DBView(name: name)
            view.wasForEveryone = true
            return view
        }
        let plants = older("All plants"), watering = older("Needs watering")
        // Ana's phone started the room with one view. McKay's had two, and its opening came second.
        let first = DatabaseDocView.openingPost([plants], docID: roomID)
        let second = DatabaseDocView.openingPost([plants, watering], docID: roomID)
        let read = DatabaseDocView.views(in: try replay([(first, "ana"), (second, "mckay")], ana: 75))
        #expect(read == [plants])
        #expect(DatabaseDocView.safelyMoved([plants, watering], in: read) == [plants])
        #expect(DatabaseDocView.unmoved([plants, watering], in: read) == [watering])

        let again = (DatabasePost(kind: .dbView, docID: roomID, view: watering), "mckay")
        let after = DatabaseDocView.views(in: try replay([(first, "ana"), (second, "mckay"), again], ana: 75))
        #expect(DatabaseDocView.safelyMoved([plants, watering], in: after) == [plants, watering])
        #expect(DatabaseDocView.unmoved([plants, watering], in: after).isEmpty)
        // One that reads back differently isn't the same view, so its original stays.
        var changed = watering
        changed.name = "Watering"
        #expect(DatabaseDocView.safelyMoved([watering], in: [changed]).isEmpty)
        // It moves beside the other as a second view, the same one from every phone, and only once.
        let apart = DatabaseDocView.apart([(watering, watering), (plants, plants)], from: [plants, changed])
        let second2 = try #require(apart.first?.moved)
        #expect(second2.id != watering.id)
        #expect(second2.name == "Needs watering 2")
        #expect(apart.last?.moved == plants)
        #expect(DatabaseDocView.unmoved(apart.map(\.moved), in: [plants, changed]) == [second2])
        #expect(DatabaseDocView.apart([(watering, watering)], from: [plants, changed, second2]).first?.moved == second2)
        #expect(DatabaseDocView.safelyMoved([second2], in: [plants, changed, second2]) == [second2])
        #expect(DatabaseDocView.views(in: nil).isEmpty)
    }

    @Test @MainActor func savingOverAViewEveryoneHadNeverSaysTheyDidNotReceiveIt() {
        let new = DatabaseSaveView.privacy(editors: 3, wasForEveryone: false)
        #expect(new == "Encrypted for the 3 people who can edit. People who can only view or comment never receive it.")
        let moved = DatabaseSaveView.privacy(editors: 1, wasForEveryone: true)
        #expect(moved.hasPrefix("Earlier versions stay readable") && !moved.contains("never receive"))
        #expect(moved.contains("the one person who can edit"))
    }

    @Test func viewsFromOlderVersionsStillOpen() throws {
        let view = DBView(name: "Needs watering")
        let data = try JSONEncoder().encode(view)
        #expect(!String(decoding: data, as: UTF8.self).contains("wasForEveryone"))
        #expect(try JSONDecoder().decode(DBView.self, from: data).wasForEveryone == nil)
    }

    @Test func saveViewSaysWhatItKeeps() {
        let view = DBView(name: "Needs watering", filters: [DBFilter(property: status.id, op: .is, value: "Thirsty")],
                          sort: DBSort(property: bed.id, ascending: true))
        #expect(view.parts([status, bed]).map(\.text) == ["Status is Thirsty", "Bed, A to Z"])
        let latest = DBView(name: "Sown", sort: DBSort(property: sown.id, ascending: false), groupBy: status.id)
        #expect(latest.parts([status, sown]).map(\.text) == ["Sown, latest first", "Grouped by Status"])
        #expect(DBView(name: "All rows").parts([status]).isEmpty)
    }
}

@Suite struct DatabaseColumnTests {
    let title = DBProperty(name: "Name", kind: .text)
    let bed = DBProperty(name: "Bed", kind: .text)
    let who = DBProperty(name: "Who", kind: .text)
    let members = [SharedRoomMember(username: "dana", level: 50)]

    private func row(_ values: [DBProperty: String]) -> DBRow {
        DBRow(order: 1, values: Dictionary(uniqueKeysWithValues: values.map { ($0.key.id.uuidString, $0.value) }))
    }

    @Test func movingKeepsTheNamingColumnFirst() {
        let all = [title, bed, who]
        #expect(DBColumns.moved(all, who.id, by: -1) == [title, who, bed])
        #expect(DBColumns.moved(all, bed.id, by: -1) == nil, "nothing moves ahead of the name")
        #expect(DBColumns.moved(all, who.id, by: 1) == nil)
        #expect(DBColumns.moved(all, title.id, by: 1) == nil)
    }

    @Test func aChangeOfTypeCountsWhatWontFitBeforeAnythingChanges() {
        let rows = [row([bed: "Bed 2"]), row([bed: "1,200"]), row([bed: "3"]), row([:])]
        let change = DBConversion.make(bed, to: .number, rows: rows, members: members)
        #expect(change.lost == ["Bed 2"])
        #expect(change.rows.map { $0.values[bed.id.uuidString] } == [nil, "1200"])
        #expect(change.warning?.title == "1 row won’t fit")
        #expect(change.warning?.detail == "“Bed 2” isn’t a number. It’ll be empty.")
    }

    @Test func eachTypeReadsTheValuesItCan() {
        func convert(_ value: String, _ to: DBProperty.Kind, from: DBProperty.Kind = .text) -> String? {
            DBConversion.convert(value, from: from, to: to, members: members)
        }
        #expect(convert("3/14/2026", .date) == "2026-03-14")
        #expect(convert("Mar 14, 2026", .date) == "2026-03-14")
        #expect(convert("soon", .date) == nil)
        #expect(convert("@Dana", .person) == "dana")
        #expect(convert("priya", .person) == nil)
        #expect(convert("seeds.example", .link) == "seeds.example")
        #expect(convert("seed packet", .link) == nil)
        #expect(convert("Yes", .checkbox) == "true")
        #expect(convert("no", .checkbox) == "")
        #expect(convert("true", .text, from: .checkbox) == "Yes")
    }

    @Test func aSelectTakesItsChoicesFromTheValuesUpToTheLimit() {
        let rows = (0...DBLimits.options).map { row([bed: "Bed \($0)"]) }
        let change = DBConversion.make(bed, to: .select, rows: rows, members: members)
        #expect(change.after.options.count == DBLimits.options)
        #expect(change.lost == ["Bed \(DBLimits.options)"])
    }

    @Test func undoPutsBackOnlyWhatNobodyChangedSince() {
        var rows = [row([bed: "Bed 2"]), row([bed: "Bed 3"]), row([bed: "Bed 4"])]
        let change = DBConversion.make(bed, to: .number, rows: rows, members: members)
        rows = change.rows
        rows[1].values[bed.id.uuidString] = "7"
        rows.remove(at: 2)
        let back = change.restoring(rows)
        #expect(back.rows.map { $0.values[bed.id.uuidString] } == ["Bed 2"])
        #expect(back.cells == [rows[0].id.uuidString: [bed.id.uuidString]])
    }

    @Test func searchLooksOnlyInTheRowsItIsGiven() {
        let date = DBProperty(name: "Date", kind: .date)
        let rows = [row([title: "Tomatoes", who: "Dana"]), row([title: "Kale", date: "2026-03-14"])]
        let all = [title, who, date]
        #expect(DatabaseQuery.search(rows, "dana", properties: all) == [rows[0]])
        #expect(DatabaseQuery.search(rows, "  ", properties: all) == rows)
        #expect(DatabaseQuery.search([rows[1]], "tomato", properties: all).isEmpty)
    }
}

@Suite struct DatabaseCellTwoUserTests {
    /// Ana's edits were made on a phone that hadn't seen McKay's, and reach the room after it.
    private func replay(_ timeline: [SharedRoomEvent], docID: UUID) -> DatabaseState {
        let history = SharedRoomHistory.reading(
            timeline: [.roles(["mckay": 100, "ana": 50])] + timeline, creators: ["mckay"],
            members: [SharedRoomMember(username: "mckay", level: 100), SharedRoomMember(username: "ana", level: 50)],
            reachedStart: true
        )
        return DatabaseState.build(history: GroupDocReplay.replay(history, expectedDocID: docID, owner: "mckay").sanitizedHistory)
    }

    private func event(_ id: String, _ sender: String, _ post: DatabasePost) throws -> SharedRoomEvent {
        .post(id: id, sender: sender, date: .now, body: try post.encoded())
    }

    @Test func twoPeopleEditingOfflineBothKeepTheirCells() throws {
        let docID = UUID()
        let schema = DBSchema.starter(title: "Garden")
        let (name, status) = (schema.properties[0].id.uuidString, schema.properties[1].id.uuidString)
        let row = DBRow(order: 1, values: [name: "Tomatoes", status: "Planned"])
        func edit(_ key: String, _ value: String) -> DatabasePost {
            var next = row
            next.values[key] = value
            var post = DatabasePost(kind: .dbRow, docID: docID, row: next)
            post.changed = [row.id.uuidString: [key]]
            return post
        }
        let opening = [
            try event("e1", "mckay", DatabasePost(kind: .doc, docID: docID, schema: schema)),
            try event("e2", "mckay", DatabasePost(kind: .dbRow, docID: docID, row: row)),
        ]
        let state = replay(opening + [try event("e3", "mckay", edit(status, "Done")),
                                      try event("e4", "ana", edit(name, "Cherry tomatoes"))], docID: docID)
        #expect(state.rows.first?.values == [name: "Cherry tomatoes", status: "Done"])

        // An older app sends no list of cells: its whole row counts, as before.
        var old = edit(name, "Old app")
        old.changed = nil
        let older = replay(opening + [try event("e3", "mckay", edit(status, "Done")), try event("e4", "ana", old)], docID: docID)
        #expect(older.rows.first?.values == [name: "Old app", status: "Planned"])
    }

    @Test func anEditSentAfterAnEditorWasMadeAViewerIsIgnored() throws {
        let docID = UUID()
        let schema = DBSchema.starter(title: "Garden")
        let name = schema.properties[0].id.uuidString
        let row = DBRow(order: 1, values: [name: "Tomatoes"])
        var changed = row
        changed.values[name] = "Weeds"
        var edit = DatabasePost(kind: .dbRow, docID: docID, row: changed)
        edit.changed = [row.id.uuidString: [name]]
        var renamed = schema
        renamed.properties[0].name = "Theirs"
        let timeline = [
            try event("e1", "mckay", DatabasePost(kind: .doc, docID: docID, schema: schema)),
            try event("e2", "ana", DatabasePost(kind: .dbRow, docID: docID, row: row)),
            .roles(["mckay": 100, "ana": 0]),
            try event("e3", "ana", edit),
            try event("e4", "ana", DatabasePost(kind: .dbSchema, docID: docID, schema: renamed)),
            try event("e5", "ana", DatabasePost(kind: .dbRemoveRow, docID: docID, rowID: row.id)),
        ]
        let state = replay(timeline, docID: docID)
        #expect(state.rows == [row], "what she did as an editor stays; nothing after counts")
        #expect(state.schema?.properties.first?.name == schema.properties.first?.name)
    }
}

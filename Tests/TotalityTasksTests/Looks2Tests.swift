import Foundation
import Testing
import TotalityCore
@testable import TotalityTasks

@Suite struct Looks2CardTests {
    private let name = DBProperty(name: "Name", kind: .text)
    private let status = DBProperty(name: "Status", kind: .select, options: ["Thirsty"])
    private let bed = DBProperty(name: "Bed", kind: .text)
    private let who = DBProperty(name: "Who", kind: .person)

    private var row: DBRow {
        DBRow(order: 1, values: [name.id.uuidString: "Kale", status.id.uuidString: "Thirsty",
                                 bed.id.uuidString: "Bed 2", who.id.uuidString: "leo"])
    }

    private func detail(_ properties: [DBProperty], sort: DBSort? = nil, hidden: Set<String> = []) -> String {
        DatabaseQuery.cardDetail(row, properties: properties, view: DBView(name: "", sort: sort), hidden: hidden,
                                 skipping: status.id)
    }

    @Test func aCardShowsTheBed() {
        #expect(detail([name, status, bed, who]) == "Bed 2")
    }

    @Test func sortingByPersonAsksForThePerson() {
        #expect(detail([name, status, bed, who], sort: DBSort(property: who.id)) == "Bed 2 · @leo")
    }

    @Test func withNoSecondTextColumnACardSaysWho() {
        #expect(detail([name, status, who]) == "@leo")
        #expect(detail([name, status, who], hidden: [who.id.uuidString]) == "")
    }
}

#if DEBUG
@Suite struct Looks2SampleTests {
    @Test func everySampleRowHasBedWhoAndBothDates() throws {
        let replay = GroupDocReplay.replay(try DatabaseSample.gardenHistory(), owner: "mckay")
        let state = DatabaseState.build(history: replay.sanitizedHistory)
        let properties = state.schema?.properties ?? []
        let needed = properties.filter { ["Bed", "Who", "Start", "Date"].contains($0.name) }
        #expect(needed.count == 4)
        #expect(state.rows.count == 5 && state.rows.allSatisfy { row in needed.allSatisfy { row.value($0) != nil } })
    }
}
#endif

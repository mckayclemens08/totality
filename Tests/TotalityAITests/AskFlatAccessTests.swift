import Foundation
import Testing
import TotalityCore
import TotalityUI
@testable import TotalityAI

@MainActor @Suite struct AskFlatAccessTests {
    private static let mailbox = AIOutsideMailbox(id: UUID(), label: "Gmail")

    /// Every way one part can be set: each level it offers, with each separate source on or off.
    private static func states(_ module: ModuleID) -> [AIAccessGrant] {
        let entry = AIAccessGrant.defaultOrder.first { $0.module == module }!
        let sources: [AISensitiveSource] = switch module {
        case .reader: [.journal]
        case .health: [.appleHealth]
        case .mail: [.outsideMailbox(mailbox.id)]
        default: []
        }
        return (entry.supportsPropose ? AIAccessMode.allCases : [.off, .read]).flatMap { mode in
            var grant = AIAccessGrant(module: module, name: entry.name, supportsPropose: entry.supportsPropose)
            grant.setMode(mode)
            guard mode != .off, let source = sources.first else { return [grant] }
            var wider = grant
            wider.setSensitiveSource(source, enabled: true)
            return [grant, wider]
        }
    }

    @Test("Every setting a person can have shows truly in the flat list")
    func everyState() {
        #expect(Set(AIAccessView.order) == Set(AIAccessGrant.defaultOrder.map(\.module)))
        #expect(AIAccessView.order.count == AIAccessGrant.defaultOrder.count)
        for module in AIAccessView.order {
            for grant in Self.states(module) {
                var grants = AIAccessGrant.emptyGrants
                grants[module] = grant
                let rows = AIAccessView.rows(grants)
                let row = rows.first { $0.id == module }
                #expect(row?.value == (grant.propose ? "Read and suggest" : grant.read ? "Read" : "Off"))
                #expect(row?.choices.contains(.act) == grant.supportsPropose)
                #expect(rows.filter { $0.id != module }.allSatisfy { $0.value == "Off" })
                for source in AIAccessView.separate(grants, mailboxes: [Self.mailbox]) {
                    #expect(source.isOn == grant.allows(source.id))
                    #expect(source.isAvailable == (source.id.module == module && grant.read))
                }
            }
        }
    }

    @Test("Everything starts Off, sensitive parts included")
    func startsOff() {
        #expect(AIAccessView.rows(AIAccessGrant.emptyGrants).allSatisfy { $0.value == "Off" })
        #expect(AIAccessView.separate(AIAccessGrant.emptyGrants, mailboxes: [Self.mailbox])
            .allSatisfy { !$0.isOn && !$0.isAvailable })
    }

    @Test("No screen word says Act")
    func words() {
        #expect(AIAccessMode.allCases.map(\.title) == ["Off", "Read", "Read and suggest"])
    }

    @Test("Where one switch covered two parts, turning one off leaves the other as it was")
    func pairs() async throws {
        let pairs: [(ModuleID, ModuleID)] = [(.mail, .messages), (.tasks, .calendar), (.reader, .groups),
                                             (.photos, .player), (.health, .hiking), (.social, .contacts),
                                             (.contacts, .calls), (.clock, .web), (.weather, .news)]
        let model = AIModel(vault: AIVault(store: AIMemoryStore(), rootKey: try ContentRootKey.generate()), engine: nil,
                            modelStore: LocalOpenModelStore(directory: nil), bridge: FakeAIBridge())
        await model.load()
        for (first, second) in pairs {
            for (off, kept) in [(first, second), (second, first)] {
                for mode in AIAccessView.choices(model.grants[kept]!) {
                    await model.setAccessMode(off, to: .read)
                    await model.setAccessMode(kept, to: mode)
                    await model.setAccessMode(off, to: .off)
                    #expect(model.grants[off]?.mode == .off)
                    #expect(model.grants[kept]?.mode == mode)
                }
                await model.setAccessMode(kept, to: .off)
            }
        }
    }

    @Test("A PDF's words carry their page; other words don't")
    func pdfPage() {
        func item(_ module: ModuleID, _ body: String) -> AIContextItem {
            AIContextItem(id: "1", module: module, title: "Permit", detail: "", body: body)
        }
        #expect(AskClaims.page(item(.reader, "Page 3\nCamp 200 feet away.")) == "Page 3")
        #expect(AskClaims.page(item(.reader, "Page 3 of the guide says so.")) == nil)
        #expect(AskClaims.page(item(.mail, "Page 3\nHello")) == nil)
    }

    @Test("Only a summary that left something out offers the download")
    func cutShort() {
        #expect(AIHomeView.wasCutShort(AIMessage(role: .assistant, text: "Tasks:\n• A\n…and 2 more")))
        #expect(!AIHomeView.wasCutShort(AIMessage(role: .assistant, text: "Tasks:\n• A")))
        #expect(!AIHomeView.wasCutShort(AIMessage(role: .user, text: "Tasks:\n…and 2 more")))
        #expect(!AIHomeView.wasCutShort(nil))
    }

    @Test("Two short answers are buttons; a choice of people is a list")
    func shortChoices() {
        let short = ["Where", "Which tent"].map { AIProposedAction(kind: .saveReaderNote, module: .reader, title: $0, body: $0) }
        #expect(AIHomeView.isShortChoice(short))
        let people = ["a", "b"].map { AIProposedAction(kind: .sendMessage, module: .messages, title: $0, body: $0) }
        #expect(!AIHomeView.isShortChoice(people))
    }

    @Test("Calendar is mustard, Tasks teal, and the day's weather has its own sign")
    func signs() {
        #expect(ModuleMark.color(.calendar, .light) == Theme.light.gold.color)
        #expect(ModuleMark.color(.tasks, .light) == Theme.light.teal.color)
        #expect(AskDayCard.weatherSign("41°, snow at 4 PM") == "snowflake")
    }
}

@MainActor @Suite(.serialized) struct AskSampleStateTests {
    @Test("First time has nothing asked before; offline and couldn't load are a search that says so")
    func states() {
        defer { AIHomeView.useDebugSample(page: nil) }
        AIHomeView.useDebugSample(page: "ask", state: "empty")
        #expect(AIHomeView.sampleThreads?.isEmpty == true)
        for (state, problem) in [("offline", AIWebSearchProblem.offline), ("failed", .down)] {
            AIHomeView.useDebugSample(page: "ask", state: state)
            #expect(AIHomeView.sampleThread?.last?.webSearch?.problem == problem)
        }
    }
}

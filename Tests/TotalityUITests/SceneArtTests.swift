import Foundation
import Testing
import TotalityCore
@testable import TotalityUI

@Suite("SceneArt & mockup palette")
@MainActor
struct SceneArtTests {
    @Test("All 21 bundled scene, sky and trail SVGs load and parse")
    func allBundledSVGsParse() throws {
        let names = SceneArt.allScenes + SceneArt.allSkies + [SceneArt.trailName]
        #expect(names.count == 21)
        let folder = try #require(SceneArt.folder)
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasSuffix(".svg") }
        #expect(Set(files) == Set(names.map { "\($0).svg" }))
        // Faces and QR codes never ship inside TotalityUI resources.
        #expect(files.allSatisfy { !$0.hasPrefix("face-") && $0 != "code.svg" })

        for name in names {
            let url = folder.appendingPathComponent("\(name).svg")
            let data = try Data(contentsOf: url)
            let doc = try #require(SceneSVGParser.parse(data: data), "Failed to parse \(name).svg")
            #expect(doc.viewBox.width > 0 && doc.viewBox.height > 0)
            #expect(!doc.nodes.isEmpty, "\(name).svg parsed empty")
        }
    }

    @Test("SceneArt.scene(for:) is deterministic and stays within the 12 scenes")
    func deterministicScenePick() {
        let a = SceneArt.scene(for: "doc-1234")
        let b = SceneArt.scene(for: "doc-1234")
        #expect(a == b)
        #expect(SceneArt.allScenes.contains(a))
        let distinct = Set((0..<100).map { SceneArt.scene(for: "item-\($0)") })
        #expect(distinct.count >= 6)
    }

    @Test("trail.svg parses smooth cubic path commands and dashed stroke")
    func trailParsesSmoothCurveAndDash() throws {
        let folder = try #require(SceneArt.folder)
        let data = try Data(contentsOf: folder.appendingPathComponent("trail.svg"))
        let doc = try #require(SceneSVGParser.parse(data: data))
        func findShapes(_ nodes: [SceneSVGNode]) -> [SceneSVGNode] {
            var out: [SceneSVGNode] = []
            for node in nodes {
                switch node.kind {
                case .shape: out.append(node)
                case .group(let children): out.append(contentsOf: findShapes(children))
                }
            }
            return out
        }
        let shapes = findShapes(doc.nodes)
        #expect(!shapes.isEmpty)
        let hasDash = shapes.contains { !$0.style.dash.isEmpty }
        #expect(hasDash, "Expected dashed trail route in trail.svg")
    }

    @Test("Mockup palette includes event bar and ring warm tokens")
    func mockupPaletteTokens() {
        #expect(Theme.light.eventBar.hex == 0xEDA04F)
        #expect(Theme.dark.eventBar.hex == 0xEDA04F)
        #expect(Theme.light.ringWarm.hex == 0xE2734F)
        #expect(Theme.dark.ringWarm.hex == 0xE2734F)
    }

    @Test("HomeGreeting formats weekday and short date separately")
    func greetingDateParts() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try #require(TimeZone(identifier: "UTC"))
        let christmas = try #require(cal.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 9)))
        #expect(HomeGreeting.title(at: christmas, calendar: cal) == "Good morning")
        let localChristmas = try #require(Calendar(identifier: .gregorian).date(
            from: DateComponents(year: 2026, month: 12, day: 25, hour: 9, minute: 41)
        ))
        #if DEBUG
        #expect(DebugSampleAssets.homeDate == localChristmas)
        #endif
        #expect(HomeGreeting.weekday(localChristmas) == "Friday")
        #expect(HomeGreeting.shortDate(localChristmas).contains("25"))
    }
}

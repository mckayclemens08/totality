import Foundation
import Testing
import TotalityUI

@Suite struct DebugSavedStateTests {
    #if DEBUG
    @Test func clockDrawsItsOwnNoticeBelowTheTitle() {
        for state in [DebugSavedState.offline, .failed] {
            #expect(DebugSavedState(module: "clock", state: state.rawValue) == state)
            #expect(DebugSavedState.notice(module: "clock", state: state.rawValue) == nil)
        }
        #expect(DebugSavedState(module: "clock", state: "empty") == nil)
    }

    @Test("Each saved-state route gives its state")
    func routes() {
        for module in ["calendar", "weather", "hiking", "health", "web", "news"] {
            #expect(DebugSavedState(module: module, state: "failed") == .failed, "\(module)")
            #expect(DebugSavedState(module: module, state: "offline") == .offline, "\(module)")
            #expect(DebugSavedState(module: module, state: "sample") == nil, "\(module)")
            #expect(DebugSavedState.notice(module: module, state: "failed") == (module == "calendar" ? nil : .failed))
        }
        #expect(DebugSavedState(module: "mail", state: "failed") == nil)
    }
    #endif

    @Test("Samples and saved-state routes are left out of Release")
    func debugOnly() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var checked = 0
        for case let file as URL in files
        where ["Weather", "Hiking", "Health", "News", "Calendar"].map({ $0 + "DebugSample.swift" }).contains(file.lastPathComponent)
            || file.lastPathComponent == "DebugSavedState.swift" {
            let text = try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            #expect(text.hasPrefix("#if DEBUG") && text.hasSuffix("#endif"), "\(file.lastPathComponent)")
            checked += 1
        }
        #expect(checked == 6)
    }
}

#if os(macOS)
import SwiftUI
import Testing
@testable import TotalityUI

/// A page's wish to hide the app's bar has to get past every page around it.
@MainActor @Suite struct ModuleBarPreferenceTests {
    private final class Box { var hides = false }

    private func wish(inner: Bool, outer: Bool) async throws -> Bool {
        let box = Box()
        let view = Color.clear
            .overlay { Color.clear.hidesModuleBar(inner) }
            .hidesModuleBar(outer)
            .onPreferenceChange(HidesModuleBar.self) { value in MainActor.assumeIsolated { box.hides = value } }
        let host = NSHostingView(rootView: view.frame(width: 100, height: 100))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 100, height: 100), styleMask: [], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        return box.hides
    }

    @Test func aPageInsideKeepsItsWish() async throws {
        #expect(try await wish(inner: true, outer: false))
        #expect(try await wish(inner: false, outer: true))
    }
}
#endif

import CoreGraphics
import Foundation
import Testing
@testable import TotalityUI

/// Closing a module by a swipe (Ruling B2), and that only its front page can.
@MainActor
struct ModuleDragTests {
    @Test func aLongSwipeClosesAndAShortOneGoesBack() {
        let drag = ModuleDrag()
        var closed = 0
        drag.close = { closed += 1 }
        drag.moved(CGSize(width: 60, height: 5), .edge)
        #expect(drag.kind == .edge && drag.offset.width == 60)
        drag.ended(CGSize(width: 60, height: 5), predicted: CGSize(width: 80, height: 5), .edge)
        #expect(closed == 0 && drag.kind == .none && drag.offset == .zero)
        drag.moved(CGSize(width: 20, height: 0), .edge)
        drag.ended(CGSize(width: 140, height: 0), predicted: .zero, .edge)
        #expect(closed == 1)
    }

    @Test func aSwipeTheOtherWayIsNotTaken() {
        let drag = ModuleDrag()
        var closed = false
        drag.close = { closed = true }
        drag.moved(CGSize(width: 10, height: 80), .edge)
        drag.ended(CGSize(width: 200, height: 300), predicted: CGSize(width: 300, height: 400), .edge)
        drag.moved(CGSize(width: 80, height: 10), .pullHeader)
        drag.ended(CGSize(width: 200, height: 300), predicted: CGSize(width: 300, height: 400), .pullHeader)
        #expect(!closed && drag.kind == .none)
    }

    /// Laid over every page, the closing swipe took a chat's Back swipe and the tap on its title.
    @Test func nothingLiesOverTheOpenModule() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let container = try String(contentsOf: root.appending(path: "Sources/TotalityUI/Home/ModuleTransition.swift"), encoding: .utf8)
        #expect(!container.contains(".overlay("))
    }
}

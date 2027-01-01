#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import TotalityUI
@testable import TotalityMessages

@MainActor @Suite struct ChatLayoutTests {
    @Test func theRecordingPanelSitsOnTheBottomEdge() throws {
        let picture = try render(BottomDock { Color(red: 1, green: 0, blue: 0).frame(height: 100) }, width: 200, height: 400)
        #expect(isRed(picture, x: 100, y: 399))
        #expect(isRed(picture, x: 100, y: 301))
        #expect(!isRed(picture, x: 100, y: 299))
    }

    @Test func theChatNameIsCenteredBetweenBackAndTheButtons() throws {
        let row = ChatHeaderRow {
            Color.blue.frame(width: 40, height: 20)
        } title: {
            Color(red: 1, green: 0, blue: 0).frame(width: 60, height: 20)
        } actions: {
            Color.blue.frame(width: 100, height: 20)
        }
        let picture = try render(row, width: 390, height: 20)
        let red = (0..<390).filter { isRed(picture, x: $0, y: 10) }
        let first = try #require(red.first), last = try #require(red.last)
        let middle = (40 + Double(Space.s2) + (390 - 100 - Double(Space.s2))) / 2
        #expect(abs(Double(first + last + 1) / 2 - middle) <= 1)
    }

    @Test func sendNamesThePersonTheCameraWasOpenedFor() {
        #expect(OnceComposeSheet.sendLabel([("Dana Whitfield", false)]) == "Send to Dana")
        #expect(OnceComposeSheet.sendLabel([("Trail Crew", true)]) == "Send to Trail Crew")
        #expect(OnceComposeSheet.sendLabel([("Dana Whitfield", false), ("Sam Okafor", false)]) == "Send to Dana +1")
        #expect(OnceComposeSheet.sendLabel([]) == "Choose who")
        #expect(OnceComposeSheet.sendLabel([nil]) == "Choose who")
    }

    private func render(_ view: some View, width: CGFloat, height: CGFloat) throws -> NSBitmapImageRep {
        let renderer = ImageRenderer(content: view.frame(width: width, height: height))
        renderer.scale = 1
        return NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
    }

    private func isRed(_ picture: NSBitmapImageRep, x: Int, y: Int) -> Bool {
        guard let color = picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
        return color.redComponent > 0.8 && color.greenComponent < 0.3 && color.blueComponent < 0.3
    }
}
#endif

import Testing
@testable import TotalityUI

@MainActor @Suite struct SheetHeightTests {
    @Test func aShortSheetIsAsTallAsWhatsInIt() {
        // 800 tall as it stands, 700 of it scrolls, 200 of content: the header's 100 and the content.
        #expect(SheetHeight.fitted(total: 800, viewport: 700, content: 200, screen: 900) == 300)
    }

    @Test func oneTallerThanTheScreenIsFull() {
        #expect(SheetHeight.fitted(total: 800, viewport: 700, content: 2000, screen: 900) == nil)
        #expect(SheetHeight.fitted(total: 800, viewport: 700, content: 710, screen: 900) == nil)
    }

    @Test func nothingToMeasureStaysFull() {
        #expect(SheetHeight.fitted(total: 800, viewport: 0, content: 200, screen: 900) == nil)
        #expect(SheetHeight.fitted(total: 800, viewport: 700, content: 0, screen: 900) == nil)
        #expect(SheetHeight.fitted(total: 0, viewport: 700, content: 200, screen: 900) == nil)
    }

    @Test func measuringAgainAtTheNewHeightChangesNothing() {
        let first = SheetHeight.fitted(total: 800, viewport: 700, content: 200, screen: 900)!
        // At its new height the header is the same, so the part that scrolls is what's left.
        let again = SheetHeight.fitted(total: first, viewport: first - 100, content: 200, screen: 900)
        #expect(SheetHeight.settled(again, after: first) == first)
    }

    @Test func largerTextMakesItTaller() {
        #expect(SheetHeight.fitted(total: 300, viewport: 200, content: 420, screen: 900) == 520)
    }

    @Test func aPointEitherWayIsLeftAlone() {
        #expect(SheetHeight.settled(301, after: 300) == 300)
        #expect(SheetHeight.settled(340, after: 300) == 340)
        #expect(SheetHeight.settled(nil, after: 300) == nil)
    }
}

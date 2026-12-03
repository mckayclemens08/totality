import CoreGraphics
import Testing
@testable import TotalityUI

@Suite("Home pill bar")
struct HomePillBarTests {
    @Test func isFrostedAtTheTopOfHome() {
        #expect(HomePillBar.isFrosted(offset: 0, previous: 200, wasFrosted: false))
    }

    @Test func clearsWhileScrollingDownAndFrostsWhileScrollingUp() {
        #expect(!HomePillBar.isFrosted(offset: 300, previous: 280, wasFrosted: true))
        #expect(HomePillBar.isFrosted(offset: 280, previous: 300, wasFrosted: false))
    }

    @Test func aSmallJitterKeepsWhatItWas() {
        #expect(!HomePillBar.isFrosted(offset: 301, previous: 300, wasFrosted: false))
        #expect(HomePillBar.isFrosted(offset: 299, previous: 300, wasFrosted: true))
    }
}

import Foundation
import Testing
@testable import TotalityCore

@Suite struct HeldLinkTests {
    let first = URL(string: "https://example.test/one")!
    let second = URL(string: "https://example.test/two")!

    @Test func aLinkWaitsUntilItCanOpenAndOpensOnce() {
        var held = HeldLink()
        #expect(held.open(first, ready: false) == nil)
        #expect(held.take(ready: false) == nil)
        #expect(held.url == first)
        #expect(held.take(ready: true) == first)
        #expect(held.take(ready: true) == nil)
    }

    @Test func aReadyAppOpensItAtOnceAndANewerLinkReplacesAWaitingOne() {
        var held = HeldLink()
        #expect(held.open(first, ready: true) == first)
        #expect(held.url == nil)
        _ = held.open(first, ready: false)
        _ = held.open(second, ready: false)
        #expect(held.take(ready: true) == second)
        #expect(held.url == nil)
    }
}

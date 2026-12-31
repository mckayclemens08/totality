import Testing
import TotalityCore

/// SOC-08: one block list over Social, Messages and Mail.
struct BlockMergeTests {
    @Test func someoneBlockedAnywhereIsListedOnce() {
        #expect(BlockMerge.names(social: ["ana", "Bo"], messages: ["bo", "kim"]) == ["ana", "bo", "kim"])
    }

    @Test func aBlockMadeInOnePlaceIsCarriedToTheOther() {
        let missing = BlockMerge.missing(social: ["ana", "bo"], messages: ["Bo", "kim"])
        #expect(missing.inMessages == ["ana"])
        #expect(missing.inSocial == ["kim"])
    }

    @Test func anUnblockWaitsForMailUntilTheyAreBlockedAgain() {
        let waiting = BlockMerge.waiting(["bo"], "Ana", waits: true)
        #expect(waiting == ["bo", "ana"])
        #expect(BlockMerge.waiting(waiting, "ana", waits: true) == ["bo", "ana"])
        #expect(BlockMerge.waiting(waiting, "ANA", waits: false) == ["bo"])
    }
}

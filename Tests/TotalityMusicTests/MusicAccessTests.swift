import Foundation
import Testing
import TotalityCore
@testable import TotalityMusic

/// iOS grants Apple Music to the iPhone, not to an account, so a second account must connect for itself.
@MainActor
struct MusicAccessTests {
    private func manager(_ store: any KeyStore) -> MusicProviderManager {
        MusicProviderManager(spotifyClientID: nil, googleClientID: nil, spotifyStore: store, ytMusicStore: nil)
    }

    @Test func anotherAccountIsNotConnectedByTheFirstOnesYes() {
        let shared = MusicMemoryKeyStore()
        let first = manager(AccountKeyStore(shared, account: "a"))
        let second = manager(AccountKeyStore(shared, account: "b"))
        first.setAppleMusicDisconnected(false)
        #expect(first.appleMusicConnected(authorized: true, hasSongs: false))
        #expect(!second.appleMusicConnected(authorized: true, hasSongs: false))
        #expect(!first.appleMusicConnected(authorized: false, hasSongs: true))
    }

    @Test func songsFromBeforeCountAndDisconnectHolds() {
        let account = manager(MusicMemoryKeyStore())
        #expect(account.appleMusicConnected(authorized: true, hasSongs: true))
        account.setAppleMusicDisconnected(true)
        #expect(!account.appleMusicConnected(authorized: true, hasSongs: true))
        account.setAppleMusicDisconnected(false)
        #expect(account.appleMusicConnected(authorized: true, hasSongs: false))
    }
}

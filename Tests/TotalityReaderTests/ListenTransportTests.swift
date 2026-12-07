import Foundation
import Testing
import TotalityCore
@testable import TotalityReader

@MainActor
struct ListenTransportTests {
    private let transport = AudioTransportCoordinator()
    private let engine = FakeSpeechEngine()
    private let listen: ListenController

    init() {
        listen = ListenController(engine: engine)
        listen.audioFocus = transport
    }

    @Test func resumeReclaimsFocusAndStopReleasesIt() throws {
        let book = try #require(ListenTrack(id: UUID(), title: "Persuasion", text: "Anne walked to the shore. The tide was out."))
        var musicPauses = 0
        transport.registerPauseHandler(for: .player) { musicPauses += 1 }
        listen.play(book)
        #expect(transport.summary?.itemID == book.id)
        #expect(transport.summary?.isPlaying == true)

        transport.perform(.togglePlayPause)
        #expect(transport.activeModule == .reader)
        #expect(transport.summary?.isPlaying == false)

        transport.claimFocus(for: .player)
        listen.togglePause()
        #expect(musicPauses == 1)
        #expect(engine.resumes == 1)
        #expect(transport.summary?.isPlaying == true)

        transport.claimFocus(for: .player)
        #expect(listen.isPaused)
        #expect(engine.pauses == 2)
        listen.jump(to: 1)
        #expect(musicPauses == 2)
        #expect(transport.summary?.canSkipBackward == true)
        #expect(transport.summary?.isPlaying == true)
        transport.perform(.stop)
        #expect(listen.current == nil)
        #expect(transport.activeModule == nil)
        #expect(transport.summary == nil)
    }

    @Test func progressAndQueueTransitionsPublishTheCurrentTrack() throws {
        let first = try #require(ListenTrack(id: UUID(), title: "Persuasion", text: "Anne walked to the shore. The tide was out."))
        let second = try #require(ListenTrack(id: UUID(), title: "Emma", text: "Emma listened to the rain."))
        listen.play(first)
        listen.enqueue(second)
        engine.onWord?(5)
        let wordProgress = try #require(transport.summary?.progress)
        #expect(wordProgress > 0)
        engine.onFinish?()
        #expect((transport.summary?.progress ?? 0) > wordProgress)
        #expect(transport.summary?.subtitle == "Sentence 2 of 2")
        #expect(transport.canPerform(.skipForward))
        transport.perform(.skipBackward)
        #expect(transport.summary?.subtitle == "Sentence 1 of 2")
        transport.perform(.skipForward)
        transport.perform(.skipForward)
        #expect(transport.summary?.itemID == second.id)
        #expect(transport.summary?.progress == 0)
        #expect(!transport.canPerform(.skipForward))
        engine.onFinish?()
        #expect(listen.current == nil)
        #expect(transport.activeModule == nil)
        #expect(transport.summary == nil)
    }

    @Test func openingAndRemovingReleaseFocusWithoutClearingMusic() throws {
        let book = try #require(ListenTrack(id: UUID(), title: "Persuasion", text: "Anne walked to the shore."))
        listen.play(book)
        let opening = listen.open(book.id, title: book.title)
        #expect(transport.summary == nil)
        listen.play(book, opened: opening)
        transport.claimFocus(for: .player)
        listen.remove(book.id)
        #expect(transport.activeModule == .player)
        listen.play(book)
        listen.remove(book.id)
        #expect(transport.activeModule == nil)
    }

    @Test func aSocialArticleKeepsItsRouteOnlyWhileThatTrackOwnsReaderPlayback() throws {
        let id = UUID()
        let source = ContentRef(module: .social, kind: .post, id: id, keyRef: .plain, preview: .init(title: "Tide pools"))
        let article = try #require(ListenTrack(id: id, title: "Tide pools", text: "The tide is out. Look for sea stars.", source: source))
        let file = try #require(ListenTrack(id: UUID(), title: "Drive field guide", text: "The rocky shore supports sea stars."))
        var checkpoints: [UUID] = []
        listen.onPosition = { item, _ in checkpoints.append(item) }
        listen.play(article)
        listen.jump(to: 1)
        #expect(transport.summary?.source == source && transport.activeModule == .reader)
        #expect(checkpoints.isEmpty)

        transport.claimFocus(for: .player)
        #expect(transport.summary?.source == nil)
        listen.togglePause()
        #expect(transport.summary?.source == source)
        listen.enqueue(file)
        transport.perform(.skipForward)
        #expect(transport.summary?.itemID == file.id && transport.summary?.source == nil)
        listen.stop()
        #expect(transport.summary == nil)
    }
}

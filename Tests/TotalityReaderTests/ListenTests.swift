import Foundation
import Testing
import TotalityCore
@testable import TotalityReader

@Suite struct ListenScriptTests {
    @Test func splitsIntoSentencesWithTrueOffsets() {
        let text = "First sentence. Second one! Third?"
        let script = ListenScript(text: text)
        #expect(script.sentences.map(\.text) == ["First sentence.", "Second one!", "Third?"])
        let utf16 = Array(text.utf16)
        for sentence in script.sentences {
            let slice = utf16[sentence.offset..<(sentence.offset + sentence.text.utf16.count)]
            #expect(String(decoding: slice, as: UTF16.self) == sentence.text)
        }
    }

    @Test("Offsets stay true after emoji, which take two UTF-16 units")
    func offsetsAfterEmoji() {
        let script = ListenScript(text: "Send 🧗 now. Next sentence.")
        #expect(script.sentences.last?.offset == "Send 🧗 now. ".utf16.count)
    }

    @Test func blankTextHasNoSentences() {
        #expect(ListenScript(text: " \n\n  ").sentences.isEmpty)
    }

    @Test func longUnpunctuatedTextIsCutAtSpaces() {
        let text = String(repeating: "word ", count: 500)
        let script = ListenScript(text: text)
        #expect(script.sentences.count > 1)
        #expect(script.sentences.allSatisfy { $0.text.count <= ListenScript.maxSentenceLength })
        #expect(script.sentences.allSatisfy { $0.text.hasPrefix("word") && $0.text.hasSuffix("word") })
    }

    @Test func offsetFindsItsSentence() {
        let script = ListenScript(text: "One here. Two here. Three here.")
        #expect(script.index(at: 0) == 0)
        #expect(script.index(at: 9) == 0)
        #expect(script.index(at: 10) == 1)
        #expect(script.index(at: 1000) == 2)
    }

    @Test("Progress moves inside a sentence, and never past where the next one starts")
    func progressInsideASentence() {
        let script = ListenScript(text: "One here. Two here. Three here.")
        #expect(script.progress(at: 0, spoken: 4) == 4.0 / 31.0)
        #expect(script.progress(at: 1) == 10.0 / 31.0)
        #expect(script.progress(at: 1, spoken: 4) == 14.0 / 31.0)
        #expect(script.progress(at: 0, spoken: 1000) == 9.0 / 31.0)
        #expect(script.progress(at: 0, spoken: -4) == 0)
    }
}

@Suite struct ListenPlacesTests {
    private func mark(_ range: Range<Int>?, in text: String) -> String? {
        guard let range else { return nil }
        return (text as NSString).substring(with: NSRange(location: range.lowerBound, length: range.count))
    }

    @Test("A sentence's place leaves out the spaces around it")
    func sentence() {
        let text = "One here.   Two here.\nThree here."
        let script = ListenScript(text: text)
        #expect(script.sentences.indices.map { mark(script.range(ofSentence: $0), in: text) } == ["One here.", "Two here.", "Three here."])
        #expect(script.range(ofSentence: 3) == nil)
        #expect(script.range(ofSentence: -1) == nil)
    }

    @Test("A word is found wherever speech lands inside it")
    func word() {
        let text = "Take the tram to Belém."
        let script = ListenScript(text: text)
        #expect(mark(script.range(ofWordIn: 0, spoken: 0), in: text) == "Take")
        #expect(mark(script.range(ofWordIn: 0, spoken: 9), in: text) == "tram")
        #expect(mark(script.range(ofWordIn: 0, spoken: 11), in: text) == "tram")
        #expect(mark(script.range(ofWordIn: 0, spoken: 22), in: text) == "Belém.")
    }

    @Test("Landing on a space stays on the word before it, and a place past the end stays on the last")
    func edges() {
        let text = "Take the tram."
        let script = ListenScript(text: text)
        #expect(mark(script.range(ofWordIn: 0, spoken: 4), in: text) == "Take")
        #expect(mark(script.range(ofWordIn: 0, spoken: 900), in: text) == "tram.")
        #expect(mark(script.range(ofWordIn: 0, spoken: -3), in: text) == "Take")
        #expect(script.range(ofWordIn: 2, spoken: 0) == nil)
    }

    @Test("Words after a doubled space or a wrapped line are still found in the document")
    func tidied() {
        let text = "We took   the long walk upriver along the bank of the\nTagus to the old town."
        let script = ListenScript(text: text)
        #expect(script.sentences.count == 1)
        let spoken = script.sentences[0].text
        let tagus = (spoken as NSString).range(of: "Tagus").location
        #expect(mark(script.range(ofWordIn: 0, spoken: tagus), in: text) == "Tagus")
        #expect(mark(script.range(ofWordIn: 0, spoken: (spoken as NSString).range(of: "the long").location), in: text) == "the")
    }

    @Test("A word hyphenated across a line is marked in both parts on the page")
    func splitWord() {
        let text = "The bridge was an extraordi-\nnary thing to cross at dusk."
        let script = ListenScript(text: text)
        let spoken = script.sentences[0].text
        #expect(spoken.contains("extraordinary"))
        let place = (spoken as NSString).range(of: "extraordinary").location
        #expect(mark(script.range(ofWordIn: 0, spoken: place), in: text) == "extraordi-\nnary")
    }

    @Test("An emoji doesn't shift the words after it")
    func emoji() {
        let text = "Send 🧗 now. Next sentence."
        let script = ListenScript(text: text)
        #expect(mark(script.range(ofWordIn: 0, spoken: 8), in: text) == "now.")
        #expect(mark(script.range(ofSentence: 1), in: text) == "Next sentence.")
    }

    @Test("A long sentence cut into pieces keeps each piece's place")
    func longPieces() {
        let text = String(repeating: "word ", count: 300)
        let script = ListenScript(text: text)
        #expect(script.sentences.count > 1)
        for index in script.sentences.indices {
            #expect(mark(script.range(ofSentence: index), in: text) == script.sentences[index].text)
        }
    }

    @Test("Two versions of a text have different fingerprints, and the same text the same one")
    func fingerprint() {
        #expect(ListenScript(text: "One. Two.").fingerprint == ListenScript(text: "One. Two.").fingerprint)
        #expect(ListenScript(text: "One. Two.").fingerprint != ListenScript(text: "One. Three.").fingerprint)
    }
}

@MainActor
@Suite struct ListenControllerTests {
    private func track(_ text: String = "One. Two. Three.", startOffset: Int = 0) throws -> ListenTrack {
        try #require(ListenTrack(id: UUID(), title: "Track", text: text, startOffset: startOffset))
    }

    @Test func playsSentencesInOrderAndClearsWhenDone() throws {
        let engine = FakeSpeechEngine()
        let listen = ListenController(engine: engine)
        var positions: [Int] = []
        listen.onPosition = { _, offset in positions.append(offset) }
        listen.play(try track())
        engine.onFinish?()
        engine.onFinish?()
        #expect(engine.spoken == ["One.", "Two.", "Three."])
        engine.onFinish?()
        #expect(listen.current == nil)
        #expect(positions == [0, 5, 10, 0])
    }

    @Test("A word moves the bar, the way a long PDF needs, and the saved position stays on a sentence")
    func wordsMoveTheBar() throws {
        let engine = FakeSpeechEngine()
        let listen = ListenController(engine: engine)
        var positions: [Int] = []
        listen.onPosition = { _, offset in positions.append(offset) }
        let text = String(repeating: "A sentence of a few plain words. ", count: 900)
        let played = try track(text)
        listen.play(played)
        #expect(listen.progress == 0)
        engine.onWord?(11)
        #expect(listen.progress == 11.0 / Double(played.script.length))
        engine.onWord?(23)
        #expect(listen.progress == 23.0 / Double(played.script.length))
        listen.stop()
        #expect(positions == [0, 0])
    }

    @Test("The next sentence starts from its own beginning, however far the last one got")
    func wordsResetWithEachSentence() throws {
        let engine = FakeSpeechEngine()
        let listen = ListenController(engine: engine)
        let played = try track("One two three. Four five six. Seven.")
        listen.play(played)
        engine.onWord?(8)
        engine.onFinish?()
        #expect(listen.progress == played.script.progress(at: 1))
        engine.onWord?(5)
        listen.skip(by: -1)
        #expect(listen.progress == 0)
    }

    @Test func theCountSaysWhichSentenceThisIs() {
        #expect(ListenBar.label(forSentence: 0, of: 3) == "1 of 3")
        #expect(ListenBar.label(forSentence: 13, of: 875) == "14 of 875")
    }

    @Test("The bar shows on the press, before the book is split, and the voice starts loading then")
    func openingShowsAtOnce() throws {
        let engine = FakeSpeechEngine()
        let listen = ListenController(engine: engine)
        let played = try track()
        let opened = listen.open(played.id, title: "Kant and the Critique of Pure Reason")
        #expect(listen.isActive)
        #expect(listen.current == nil)
        #expect(ListenBar.status(listen) == "Getting the book ready.")
        #expect(engine.warmUps == [true])
        listen.play(played, opened: opened)
        #expect(listen.opening == nil)
        #expect(engine.spoken == ["One."])
    }

    @Test("A book that arrives after Stop, or after something else was opened, doesn't play")
    func aLateBookIsDropped() throws {
        let engine = FakeSpeechEngine()
        let listen = ListenController(engine: engine)
        let first = try track()
        let stopped = listen.open(first.id, title: "First")
        listen.stop()
        listen.play(first, opened: stopped)
        #expect(listen.current == nil)
        #expect(!listen.isActive)

        let old = listen.open(first.id, title: "First")
        let second = try track("Four. Five.")
        let newer = listen.open(second.id, title: "Second")
        listen.play(first, opened: old)
        #expect(listen.current == nil)
        listen.play(second, opened: newer)
        #expect(engine.spoken == ["Four."])
    }

    @Test func nothingToReadTakesTheBarAway() throws {
        let listen = ListenController(engine: FakeSpeechEngine())
        let opened = listen.open(UUID(), title: "Blank")
        listen.cancel(opened)
        #expect(!listen.isActive)
    }

    @Test("Queueing while a book is being got ready waits its turn")
    func queueingWhileOpening() throws {
        let engine = FakeSpeechEngine()
        let listen = ListenController(engine: engine)
        let first = try track()
        let opened = listen.open(first.id, title: "First")
        listen.enqueue(try track("Four. Five."))
        #expect(engine.spoken.isEmpty)
        listen.play(first, opened: opened)
        #expect(engine.spoken == ["One."])
        #expect(listen.queue.count == 1)
    }

    @Test func resumesFromTheSavedPosition() throws {
        let engine = FakeSpeechEngine()
        ListenController(engine: engine).play(try track(startOffset: 6))
        #expect(engine.spoken == ["Two."])
    }

    @Test func queueAdvancesWhenATrackEnds() throws {
        let engine = FakeSpeechEngine()
        let listen = ListenController(engine: engine)
        listen.enqueue(try track("First track."))
        listen.enqueue(try track("Second track."))
        #expect(listen.queue.count == 1)
        engine.onFinish?()
        #expect(engine.spoken == ["First track.", "Second track."])
        #expect(listen.queue.isEmpty)
    }

    @Test func playSingleKeepsExistingReaderQueueSeparate() throws {
        let engine = FakeSpeechEngine()
        let coordinator = AudioTransportCoordinator()
        let listen = ListenController(engine: engine)
        listen.audioFocus = coordinator

        let queued = try #require(ListenTrack(id: UUID(), title: "Chapter 1", text: "Chapter one.", source: nil))
        let first = try #require(ListenTrack(id: UUID(), title: "First", text: "Opening note.", source: nil))
        listen.enqueue(first)
        listen.enqueue(queued)
        #expect(listen.queue.map(\.id) == [queued.id])

        let newsRef = ContentRef(module: .news, kind: .newsArticle, id: UUID(), keyRef: .plain, preview: .init(title: "Snowpack"))
        let single = try #require(ListenTrack(id: newsRef.id, title: "AP News — Snowpack", text: "Sensors steady.", source: newsRef))
        listen.playSingle(single)
        #expect(listen.current?.id == newsRef.id)
        #expect(listen.current?.source == newsRef)
        #expect(listen.queue.map(\.id) == [queued.id])
        #expect(coordinator.summary?.canSkipForward == false)

        // Finishing or stopping standalone playback does not pull from or wipe the Reader queue.
        engine.onFinish?()
        #expect(listen.current == nil)
        #expect(listen.queue.map(\.id) == [queued.id])
        #expect(engine.spoken == ["Opening note.", "Sensors steady."])

        listen.playSingle(single)
        listen.stop()
        #expect(listen.current == nil)
        #expect(listen.queue.map(\.id) == [queued.id])

        let next = try track("Field notes.")
        listen.enqueue(next)
        #expect(listen.current?.id == queued.id)
        #expect(listen.queue.map(\.id) == [next.id])
    }

    @Test func skipStaysInsideTheTrack() throws {
        let engine = FakeSpeechEngine()
        let listen = ListenController(engine: engine)
        listen.play(try track())
        listen.skip(by: -5)
        listen.skip(by: 9)
        #expect(engine.spoken == ["One.", "One.", "Three."])
    }

    @Test func pauseAndResumeUseTheEngine() throws {
        let engine = FakeSpeechEngine()
        let listen = ListenController(engine: engine)
        listen.play(try track())
        listen.togglePause()
        #expect(listen.isPaused)
        listen.togglePause()
        #expect(!listen.isPaused)
        #expect(engine.pauses == 1 && engine.resumes == 1)
        #expect(engine.spoken == ["One."])
    }

    @Test("Jumping reads from that sentence, moves the bar, and saves the place")
    func jump() throws {
        let engine = FakeSpeechEngine()
        let listen = ListenController(engine: engine)
        var saved: [Int] = []
        listen.onPosition = { saved.append($1) }
        listen.play(try track())
        engine.onWord?(2)
        listen.jump(to: 2)
        #expect(engine.spoken == ["One.", "Three."])
        #expect(listen.sentence == 2)
        #expect(listen.spoken == 0)
        #expect(listen.progress == 10.0 / 16.0)
        #expect(saved.last == 10)
    }

    @Test("A jump past either end stays in the track, and with nothing playing it does nothing")
    func jumpEdges() throws {
        let engine = FakeSpeechEngine()
        let listen = ListenController(engine: engine)
        listen.jump(to: 1)
        #expect(engine.spoken.isEmpty)
        listen.play(try track())
        listen.jump(to: 99)
        #expect(listen.sentence == 2)
        listen.jump(to: -5)
        #expect(listen.sentence == 0)
    }

    @Test("A jump while paused plays, because that's what tapping a sentence asks for")
    func jumpWhilePaused() throws {
        let engine = FakeSpeechEngine()
        let listen = ListenController(engine: engine)
        listen.play(try track())
        listen.togglePause()
        listen.jump(to: 1)
        #expect(!listen.isPaused)
        #expect(engine.spoken == ["One.", "Two."])
    }

    @Test func speedChangeRestartsTheSentence() throws {
        let engine = FakeSpeechEngine()
        let listen = ListenController(engine: engine)
        listen.play(try track())
        listen.setSpeed(1.5)
        #expect(engine.spoken == ["One.", "One."])
        #expect(engine.speeds == [1, 1.5])
    }

    @Test("A change while paused waits for play")
    func changeWhilePausedStaysSilent() throws {
        let engine = FakeSpeechEngine()
        let listen = ListenController(engine: engine)
        listen.play(try track())
        listen.togglePause()
        listen.setSpeed(1.5)
        #expect(engine.spoken == ["One."])
        listen.togglePause()
        #expect(engine.spoken == ["One.", "One."])
        #expect(engine.speeds.last == 1.5)
        #expect(engine.resumes == 0)
        #expect(!listen.isPaused)
    }

    @Test func stopRemembersWhereItWas() throws {
        let engine = FakeSpeechEngine()
        let listen = ListenController(engine: engine)
        var last = -1
        listen.onPosition = { _, offset in last = offset }
        listen.enqueue(try track())
        listen.enqueue(try track())
        listen.skip(by: 1)
        listen.stop()
        #expect(last == 5)
        #expect(listen.current == nil && listen.queue.isEmpty)
    }

    @Test func removingTheCurrentItemMovesOnAndSavesNothing() throws {
        let engine = FakeSpeechEngine()
        let listen = ListenController(engine: engine)
        let first = try track("First track.")
        listen.enqueue(first)
        listen.enqueue(try track("Second track."))
        var reported: [UUID] = []
        listen.onPosition = { id, _ in reported.append(id) }
        listen.remove(first.id)
        #expect(listen.current?.title == "Track")
        #expect(engine.spoken.last == "Second track.")
        #expect(!reported.contains(first.id))
    }

    @Test func removingAQueuedItemLeavesPlaybackAlone() throws {
        let engine = FakeSpeechEngine()
        let listen = ListenController(engine: engine)
        let queued = try track("Queued.")
        listen.enqueue(try track("Playing."))
        listen.enqueue(queued)
        listen.remove(queued.id)
        #expect(listen.queue.isEmpty)
        #expect(listen.current != nil)
    }

    @Test func nothingToSayIsNotATrack() {
        #expect(ListenTrack(id: UUID(), title: "Empty", text: "  ") == nil)
    }

    @Test func systemPlaybackPreservesUserSpeedMultipliers() {
        for speed in ListenController.speeds {
            #expect(SystemSpeechEngine.playbackRate(for: speed) == speed)
        }
        #expect(SystemSpeechEngine.playbackRate(for: 100) == 2)
        #expect(SystemSpeechEngine.playbackRate(for: .nan) == 1)
    }

    /// Runs the real synthesizer silently, when TOTALITY_SPEECH_TEST is set. It proves the adapter
    /// delivers word and finish callbacks, which the fake engine cannot.
    @Test func systemEngineFinishesASentence() async throws {
        guard ProcessInfo.processInfo.environment["TOTALITY_SPEECH_TEST"] != nil else { return }
        let engine = SystemSpeechEngine()
        engine.volume = 0
        let listen = ListenController(engine: engine)
        var words: [Int] = []
        let forward = engine.onWord
        engine.onWord = {
            words.append($0)
            forward?($0)
        }
        listen.play(try track("One two three. Four."))
        for _ in 0..<300 where listen.current != nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(listen.current == nil)
        #expect(words.contains(4))
    }

    /// Runs the real synthesizer silently too, because stopping and restarting it is what can go wrong.
    @Test("Skip keeps speaking from the new sentence, even from a pause and at both ends")
    func systemEngineSkips() async throws {
        guard ProcessInfo.processInfo.environment["TOTALITY_SPEECH_TEST"] != nil else { return }
        let engine = SystemSpeechEngine()
        engine.volume = 0
        let listen = ListenController(engine: engine)
        var words = 0
        let forward = engine.onWord
        engine.onWord = {
            words += 1
            forward?($0)
        }
        func speechMoved() async throws -> Bool {
            let start = words
            for _ in 0..<100 where words == start {
                try await Task.sleep(for: .milliseconds(50))
            }
            return words > start
        }
        let sentence = "This sentence has plenty of words in it so that it takes a while to say out loud."
        listen.play(try track([sentence, sentence, sentence].joined(separator: " ")))
        #expect(try await speechMoved())

        listen.skip(by: 1)
        #expect(listen.sentence == 1)
        #expect(try await speechMoved())

        listen.skip(by: -1)
        #expect(listen.sentence == 0)
        #expect(try await speechMoved())

        listen.skip(by: -1)
        #expect(listen.sentence == 0)
        #expect(try await speechMoved())

        listen.togglePause()
        listen.skip(by: 1)
        #expect(listen.sentence == 1)
        #expect(!listen.isPaused)
        #expect(try await speechMoved())

        listen.skip(by: 5)
        #expect(listen.sentence == 2)
        #expect(try await speechMoved())

        for _ in 0..<300 where listen.current != nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(listen.current == nil)
    }
}

@MainActor
@Suite struct ReaderModelTests {
    private func model(store: MemoryBlobStore = MemoryBlobStore()) throws -> (ReaderModel, FakeSpeechEngine) {
        let engine = FakeSpeechEngine()
        return (ReaderModel(vault: try newVault(store: store), listen: ListenController(engine: engine)), engine)
    }

    @Test("The home tile says nothing until the library has opened")
    func glanceWaitsForLoad() async throws {
        let (model, _) = try model()
        #expect(model.glance == nil)
        await model.load()
        #expect(model.glance == ModuleGlance(lines: ["Nothing saved yet"], isQuiet: true))
    }

    @Test("With nothing opened, the home tile lists the latest changes, then how many there are")
    func glanceListsRecent() async throws {
        let (model, _) = try model()
        for title in ["Lease", "Tax notes", "Trail map"] {
            let note = try #require(await model.newNote())
            #expect(await model.saveNote(note.id, title: title, body: "Notes on \(title)"))
        }
        await model.load()
        #expect(model.glance?.lines == ["Trail map", "Tax notes", "Lease", "3 items"])
    }

    @Test("The home tile puts what was opened last ahead of what changed last")
    func glanceFollowsOpening() async throws {
        let (model, _) = try model()
        var first: UUID?
        for title in ["Lease", "Tax notes", "Trail map"] {
            let note = try #require(await model.newNote())
            #expect(await model.saveNote(note.id, title: title, body: "Notes on \(title)"))
            first = first ?? note.id
        }
        await model.load()
        await model.markOpened(try #require(first))
        #expect(model.glance?.lines == ["Lease", "Trail map", "Tax notes", "3 items"])
        await model.load()
        #expect(model.glance?.lines == ["Lease", "Trail map", "Tax notes", "3 items"])
    }

    @Test("One item is one item, and the list stops at five titles")
    func glanceCounts() async throws {
        let (model, _) = try model()
        let first = try #require(await model.newNote())
        #expect(await model.saveNote(first.id, title: "Lease", body: "Rent is due on the first"))
        await model.load()
        #expect(model.glance?.lines == ["Lease", "1 item"])
        for number in 1...6 {
            let note = try #require(await model.newNote())
            #expect(await model.saveNote(note.id, title: "Chapter \(number)", body: "Draft"))
        }
        await model.load()
        #expect(model.glance?.lines.count == 6)
        #expect(model.glance?.lines.last == "7 items")
    }

    @Test("What's playing comes first and isn't listed twice")
    func glanceShowsListening() async throws {
        let (model, _) = try model()
        let note = try #require(await model.newNote())
        #expect(await model.saveNote(note.id, title: "Lease", body: "Rent is due on the first"))
        await model.load()
        model.listen.play(try #require(ListenTrack(id: note.id, title: "Lease", text: "Rent is due on the first.")))
        #expect(model.glance?.lines == ["Listening to Lease", "1 item"])
    }

    @Test("Each title on the tile opens that item, and the count opens nothing")
    func glanceLinesOpenTheirItems() async throws {
        let (model, _) = try model()
        var ids: [UUID] = []
        for title in ["Lease", "Tax notes", "Trail map"] {
            let note = try #require(await model.newNote())
            #expect(await model.saveNote(note.id, title: title, body: "Notes on \(title)"))
            ids.append(note.id)
        }
        await model.load()
        #expect(model.glance?.lines == ["Trail map", "Tax notes", "Lease", "3 items"])
        #expect((0...3).map(model.glanceItem(at:)) == [ids[2], ids[1], ids[0], nil])
    }

    @Test("What's playing stays in step with the lines, even when it's listed first")
    func glanceLinesFollowListening() async throws {
        let (model, _) = try model()
        let lease = try #require(await model.newNote())
        #expect(await model.saveNote(lease.id, title: "Lease", body: "Rent is due on the first"))
        let map = try #require(await model.newNote())
        #expect(await model.saveNote(map.id, title: "Trail map", body: "North along the ridge"))
        await model.load()
        model.listen.play(try #require(ListenTrack(id: lease.id, title: "Lease", text: "Rent is due on the first.")))
        #expect(model.glance?.lines == ["Listening to Lease", "Trail map", "2 items"])
        #expect((0...2).map(model.glanceItem(at:)) == [lease.id, map.id, nil])
    }

    @Test("Listening to a Social article leaves Reader’s glance and links on the library")
    func glanceIgnoresSocialPlayback() async throws {
        let (model, _) = try model()
        let note = try #require(await model.newNote())
        #expect(await model.saveNote(note.id, title: "Trail map", body: "North along the ridge"))
        await model.load()
        let source = ContentRef(module: .social, kind: .post, id: UUID(), keyRef: .plain,
                                preview: .init(title: "Tide pools"))
        model.listen.play(try #require(ListenTrack(id: source.id, title: source.preview.title,
                                                  text: "The tide is out.", source: source)))

        #expect(model.listen.current?.source == source)
        #expect(model.glance?.lines == ["Trail map", "1 item"])
        #expect((0...1).map(model.glanceItem(at:)) == [note.id, nil])
    }

    @Test("A note deleted while open opens the kept copy, so typing doesn't make another each pause")
    func aKeptCopyOpens() async throws {
        let (model, _) = try model()
        let opened = try #require(await model.newNote())
        await model.delete(opened)
        let result = await model.saveNote(opened.id, title: "Plan", body: "still typing", basedOn: opened.updatedAt)
        guard case .keptAsCopy(let copy) = result else {
            Issue.record("Expected a copy")
            return
        }
        #expect(model.requestedItem == copy.id)
        #expect(model.notice != nil)
    }

    @Test("Old deletions go when the Reader loads, so 30 days holds on a device that's offline")
    func purgeWithoutSync() async throws {
        let store = MemoryBlobStore()
        let (model, _) = try model(store: store)
        let note = try #require(await model.newNote())
        await model.delete(note)
        #expect(model.trash.count == 1)
        let old = Date().addingTimeInterval(-ReaderVault.trashLifetime - 60)
        try store.write(Data(ISO8601DateFormatter().string(from: old).utf8), as: "\(note.id.uuidString.lowercased()).trashed")
        await model.load()
        #expect(model.trash.isEmpty)
    }

    @Test("Deleting a folder takes everything inside out of Listen, and Restore brings it all back")
    func deletingAFolder() async throws {
        let (model, _) = try model()
        await model.newFolder("Climbing", in: nil)
        let folder = try #require(model.library.folders.first)
        let note = try #require(await model.newNote(in: folder.id))
        await model.saveNote(note.id, title: "Beta", body: "Crimp left, flag right.")
        await model.startListening(to: note.id)
        #expect(model.listen.current?.id == note.id)
        await model.delete(folder)
        #expect(model.listen.current == nil)
        #expect(model.items.isEmpty)
        #expect(model.trash.map(\.item.title) == ["Climbing"])
        await model.restore(folder)
        #expect(model.items.map(\.title) == ["Beta"])
        #expect(model.trash.isEmpty)
    }

    @Test func aFailedImportSaysWhichFileAndKeepsTheRest() async throws {
        let (model, _) = try model()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let good = directory.appendingPathComponent("Good.txt")
        try Data("Fine.".utf8).write(to: good)
        await model.importFiles([directory.appendingPathComponent("Missing.txt"), good])
        #expect(model.items.map(\.title) == ["Good"])
        #expect(model.notice?.contains("Missing.txt") == true)
    }

    @Test func listenResumesAndSavesPosition() async throws {
        let (model, engine) = try model()
        let note = try #require(await model.newNote())
        await model.saveNote(note.id, title: "Note", body: "One. Two.")
        await model.startListening(to: note.id)
        model.listen.skip(by: 1)
        model.listen.stop()
        for _ in 0..<50 {
            await model.load()
            if model.items.first?.listenPosition == 5 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.items.first?.listenPosition == 5)
        await model.startListening(to: note.id)
        #expect(engine.spoken.last == "Two.")
    }

    @Test("A rename shows in open search results and the item reads back current")
    func searchResultsFollowARename() async throws {
        let (model, _) = try model()
        let note = try #require(await model.newNote())
        await model.saveNote(note.id, title: "Budget", body: "Numbers")
        model.query = "budget"
        await model.search()
        await model.saveNote(note.id, title: "Budget plan", body: "Numbers")
        #expect(model.hits.map(\.item.title) == ["Budget plan"])
        #expect(try await model.currentItem(note.id).title == "Budget plan")
    }

    @Test func reopeningPlayerKeepsCurrentSpeech() async throws {
        let (model, engine) = try model()
        let note = try #require(await model.newNote())
        await model.saveNote(note.id, title: "Note", body: "One. Two.")
        model.playerTimer.start(.minutes(15), listen: model.listen)
        await model.openListenPlayer(for: note.id)
        #expect(model.showsListenPlayer)
        #expect(model.playerTimer.isActive)
        #expect(!model.showsFloatingPlaybackBar(routeOpens: note.id))
        let journalToken = UUID()
        let otherNote = try #require(await model.newNote())
        await model.saveNote(otherNote.id, title: "Day 2", body: "Alpha")
        model.beginReading(note.id, token: journalToken)
        #expect(!model.showsFloatingPlaybackBar(routeOpens: nil))
        #expect(model.visibleReadingID(routeReadingID: nil) == note.id)
        model.beginReading(otherNote.id, token: journalToken)
        #expect(model.showsFloatingPlaybackBar(routeOpens: nil))
        #expect(model.visibleReadingID(routeReadingID: nil) == otherNote.id)
        let staleToken = UUID()
        model.endReading(token: staleToken)
        #expect(model.visibleReadingID(routeReadingID: nil) == otherNote.id)
        model.beginReading(nil, token: journalToken)
        #expect(model.visibleReadingID(routeReadingID: nil) == nil)
        model.endReading(token: journalToken)
        #expect(model.showsFloatingPlaybackBar(routeOpens: UUID()))
        model.showsListenPlayer = false
        await model.openListenPlayer(for: note.id)
        #expect(model.showsListenPlayer)
        #expect(model.playerTimer.isActive)
        #expect(engine.spoken == ["One."])
    }

    @Test func folderShelfSortsByOpenedTimestampNotEditTime() async throws {
        let (model, _) = try model()
        await model.newFolder("Reading", in: nil)
        let folder = try #require(model.library.folders.first { $0.title == "Reading" })
        var folderNotes: [ReaderItem] = []
        for i in 1...7 {
            let item = try #require(await model.newNote(in: folder.id))
            await model.saveNote(item.id, title: "Folder \(i)", body: "Body \(i)")
            await model.markOpened(item.id)
            folderNotes.append(item)
            try await Task.sleep(for: .milliseconds(5))
        }
        // Editing the earliest opened item bumps updatedAt, not openingDate, so it must not enter or evict the top 6.
        await model.saveNote(folderNotes[0].id, title: "Folder 1 Edited", body: "New text")
        let folderShelfIDs = model.localRecentlyOpenedShelf(in: folder.id).map(\.id)
        #expect(folderShelfIDs.count == 6)
        #expect(!folderShelfIDs.contains(folderNotes[0].id))
        #expect(Set(folderShelfIDs) == Set(folderNotes.dropFirst().map(\.id)))
    }

    @Test func localShelfIsNotEvictedByDriveActivity() async throws {
        let (model, _) = try model()
        let first = try #require(await model.newNote())
        await model.saveNote(first.id, title: "Local A", body: "Alpha")
        await model.markOpened(first.id)
        let second = try #require(await model.newNote())
        await model.saveNote(second.id, title: "Local B", body: "Beta")
        await model.markOpened(second.id)

        let driveKey = try ContentRootKey.generate()
        let future = Date().addingTimeInterval(3600)
        let drive = GoogleDrive(accounts: nil, store: MemoryBlobStore(), rootKey: driveKey, now: { future })
        for i in 1...6 {
            try await drive.noteOpened(DriveEntry(id: "d\(i)", name: "Drive \(i).pdf", mime: "application/pdf"), account: "test@example.com")
        }
        let driveModel = DriveModel(drive: drive)
        await driveModel.load()
        model.drive = driveModel

        #expect(model.recentlyOpenedShelf.allSatisfy { $0.localItem == nil })
        #expect(Set(model.localRecentlyOpenedShelf.map(\.id)) == [first.id, second.id])
    }

    @Test func deletingAnItemStopsItPlaying() async throws {
        let (model, engine) = try model()
        let note = try #require(await model.newNote())
        await model.saveNote(note.id, title: "Note", body: "One. Two.")
        await model.startListening(to: note.id)
        await model.delete(note)
        #expect(model.listen.current == nil)
        #expect(engine.spoken == ["One."])
    }

    @Test func addToQueueStartsWhenNothingIsPlaying() async throws {
        let (model, engine) = try model()
        let first = try #require(await model.newNote())
        let second = try #require(await model.newNote())
        await model.saveNote(first.id, title: "A", body: "First.")
        await model.saveNote(second.id, title: "B", body: "Second.")
        await model.addToQueue(first.id)
        await model.addToQueue(second.id)
        #expect(engine.spoken == ["First."])
        #expect(model.listen.queue.map(\.id) == [second.id])
    }

    @Test func listeningToAnEmptyNoteExplains() async throws {
        let (model, engine) = try model()
        let note = try #require(await model.newNote())
        await model.startListening(to: note.id)
        #expect(engine.spoken.isEmpty)
        #expect(model.notice != nil)
    }

    @Test func aDamagedItemStaysVisibleUntilItsRecordIsRemoved() async throws {
        let store = MemoryBlobStore()
        let (model, _) = try model(store: store)
        let note = try #require(await model.newNote())
        let metadata = "\(note.id.uuidString.lowercased()).meta"
        try store.write(Data([1, 2, 3]), as: metadata)
        await model.load()
        #expect(model.items.map(\.id) == [note.id])
        #expect(model.unreadable == 1)
        try store.delete(metadata)
        await model.load()
        #expect(model.items.isEmpty)
        #expect(model.unreadable == 0)
    }
}

import AVFoundation
import Foundation
import Testing
import TotalityCore
import TotalityUI
import UniformTypeIdentifiers
@testable import TotalityReader

#if os(macOS)
import WebKit
#endif

// MARK: - Editor slash commands, source mode & Markdown export

@Suite struct EditorPowerToolsTests {
    @Test("Slash commands include all required blocks and filter by query or alias")
    func slashCommandFiltering() {
        let all = WritingSlashCommand.allCases
        #expect(all.contains(.h1))
        #expect(all.contains(.h2))
        #expect(all.contains(.h3))
        #expect(all.contains(.bullet))
        #expect(all.contains(.numbered))
        #expect(all.contains(.task))
        #expect(all.contains(.quote))
        #expect(all.contains(.callout))
        #expect(all.contains(.wikilink))
        #expect(all.contains(.codeBlock))
        #expect(all.contains(.divider))

        #expect(WritingSlashCommand.matching("").count == all.count)
        #expect(WritingSlashCommand.matching("/").count == all.count)
        #expect(WritingSlashCommand.matching("call") == [.callout])
        #expect(WritingSlashCommand.matching("/wiki") == [.wikilink])
        #expect(WritingSlashCommand.matching("h2") == [.h2])
        #expect(WritingSlashCommand.matching("hr") == [.divider])
        #expect(WritingSlashCommand.matching("todo") == [.task])
        // Pages without a note's photos or doc links never offer them, whatever is typed.
        #expect(!WritingBar.commands.contains(.photo) && !WritingBar.commands.contains(.wikilink))
        #expect(WritingSlashCommand.matching("photo", in: WritingBar.commands).isEmpty)
        #expect(WritingSlashCommand.matching("h2", in: WritingBar.commands) == [.h2])
        #expect(WritingSlashCommand.matching("code") == [.codeBlock])
        #expect(WritingSlashCommand.matching("nonexistent").isEmpty)
    }

    @Test("Slash bridge messages are parsed strictly and invalid payloads dropped")
    func slashMessageParsing() {
        #expect(
            WritingMessage.parse(["type": "slash", "active": true, "query": "call", "from": 4, "to": 9])
            == .slash(WritingSlashState(active: true, query: "call", from: 4, to: 9))
        )
        #expect(WritingMessage.parse(["type": "slash", "active": false]) == .slash(WritingSlashState()))
        #expect(WritingMessage.parse(["type": "slash", "active": true, "query": "ok", "from": 5, "to": 3]) == nil)
        #expect(WritingMessage.parse(["type": "slash", "active": true, "query": String(repeating: "a", count: 25), "from": 0, "to": 26]) == nil)
    }

    @Test("Mention bridge messages are parsed strictly, and a doc's mention link opens as a mention")
    func mentionMessageParsing() {
        #expect(
            WritingMessage.parse(["type": "mention", "active": true, "query": "pri", "from": 4, "to": 8])
            == .mention(WritingSlashState(active: true, query: "pri", from: 4, to: 8))
        )
        #expect(WritingMessage.parse(["type": "mention", "active": false]) == .mention(WritingSlashState()))
        #expect(WritingMessage.parse(["type": "mention", "active": true, "query": "", "from": 4, "to": 4]) == nil)
        #expect(WritingMessage.parse(["type": "mention", "active": true, "query": String(repeating: "a", count: 41), "from": 0, "to": 42]) == nil)

        let id = UUID()
        // Opening needs only where it lives; the link alone doesn't carry the words.
        guard case .item(.reader, .note, let found, _)? = DocMentionLink.mention(at: "totality:item/reader/note/\(id.uuidString.lowercased())") else {
            Issue.record("A note's mention link should open as that note")
            return
        }
        #expect(found == id)
        #expect(DocMentionLink.mention(at: "https://example.com") == nil)
        // People go in as links, since a bare @name is a citation key in a doc.
        let person = WritingEditorController.docText(.person(handle: "priya"))
        #expect(person == "@[priya](totality:person/priya)")
        let slashed = WritingEditorController.docText(.item(module: .reader, kind: .note, id: id, title: "Paths\\"))
        #expect(slashed == "@[Paths](totality:item/reader/note/\(id.uuidString.lowercased()))")
        let caret = WritingEditorController.docText(.item(module: .reader, kind: .note, id: id, title: "^draft"))
        #expect(caret == "@[draft](totality:item/reader/note/\(id.uuidString.lowercased()))")
        let piped = WritingEditorController.docText(.item(module: .reader, kind: .note, id: id, title: "Research | Planning"))
        #expect(piped == "@[Research / Planning](totality:item/reader/note/\(id.uuidString.lowercased()))")
        let cited = WritingEditorController.docText(.item(module: .reader, kind: .note, id: id, title: "Notes from @smith2020"))
        #expect(!cited.dropFirst().contains("@"))
        #expect(!WritingEditorController.docText(.item(module: .reader, kind: .note, id: id, title: "The `x")).contains("`"))
        #expect(DocMentionLink.mention(at: "totality:person/priya") == .person(handle: "priya"))
        #expect(DocMentionLink.mention(at: "totality:item/nowhere") == nil)
    }

    @Test("Source mode toggles cleanly in WritingSettings dictionary")
    func sourceModeSetting() {
        var settings = WritingSettings()
        #expect(settings.sourceMode == false)
        #expect(settings.dictionary["source"] == false)
        settings.sourceMode = true
        #expect(settings.dictionary["source"] == true)
    }

    @Test("Markdown export produces UTF-8 data and format error messages match format")
    func markdownExportAndFailureMessages() {
        let markdown = "# Field Report\n\n> [!NOTE]\n> Trail open. #hiking"
        let data = MarkdownExporter.data(from: markdown)
        #expect(String(decoding: data, as: UTF8.self) == markdown)
        #expect(ExportFormat.markdown.fileExtension == "md")
        #expect(ExportFormat.markdown.contentType == ExportFile.markdown)
        #expect(SavedFile.writableContentTypes.contains(ExportFile.markdown))

        #expect(ExportSheet.failureMessage(for: .pdf) == "The PDF couldn't be made. Try again.")
        #expect(ExportSheet.failureMessage(for: .word) == "The Word file couldn't be made. Try again.")
        #expect(ExportSheet.failureMessage(for: .markdown) == "The Markdown file couldn't be made. Try again.")
    }

    @Test("Callout markers read naturally in MarkdownText plainText")
    func calloutPlainText() {
        let md = "> [!NOTE]\n> Keep the trail log updated."
        #expect(MarkdownText.plainText(md) == "Note:\nKeep the trail log updated.")
    }
}

#if os(macOS)
@MainActor
@Suite(.serialized) struct EditorPowerToolsWebTests {
    private func readyEditor(_ text: String, settings: WritingSettings = WritingSettings()) async throws -> WritingEditorController {
        let rules = WritingRules(directory: FileManager.default.temporaryDirectory.appendingPathComponent("WritingRulesTests-\(UUID())"))
        let editor = WritingEditorController(rules: rules)
        await editor.start()
        try #require(editor.webView).frame = CGRect(x: 0, y: 0, width: 600, height: 800)
        editor.load(text, settings: settings)
        for _ in 0..<200 where editor.phase != .ready {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(editor.phase == .ready)
        return editor
    }

    @Test("Source mode toggles live preview off and adds tl-source class")
    func sourceModeWebToggle() async throws {
        let editor = try await readyEditor("# Heading\n\n**Bold** text")
        let webView = try #require(editor.webView)
        let hasSourceBefore = try await webView.callAsyncJavaScript("return document.documentElement.classList.contains('tl-source')", arguments: [:], in: nil, contentWorld: .page) as? Bool
        #expect(hasSourceBefore == false)

        editor.apply(WritingSettings(sourceMode: true))
        try await Task.sleep(for: .milliseconds(80))
        let hasSourceAfter = try await webView.callAsyncJavaScript("return document.documentElement.classList.contains('tl-source')", arguments: [:], in: nil, contentWorld: .page) as? Bool
        #expect(hasSourceAfter == true)

        // In source mode, raw markdown markers stay visible inside .cm-content.
        let rendered = try await webView.callAsyncJavaScript("return document.querySelector('.cm-content').innerText", arguments: [:], in: nil, contentWorld: .page) as? String
        #expect(rendered?.contains("**Bold**") == true)
        #expect(rendered?.contains("# Heading") == true)
    }

    @Test("Slash commands insert callout, code block, and divider cleanly")
    func slashCommandsInWebView() async throws {
        let editor = try await readyEditor("/call")
        _ = await editor.call("slashCommand", ["id": "callout", "from": 0, "to": 5])
        await editor.flush()
        #expect(editor.text == "> [!NOTE]\n> ")

        editor.load("/code")
        for _ in 0..<40 { try await Task.sleep(for: .milliseconds(10)) }
        _ = await editor.call("slashCommand", ["id": "codeBlock", "from": 0, "to": 5])
        await editor.flush()
        #expect(editor.text == "```\n\n```")

        editor.load("/divider")
        for _ in 0..<40 { try await Task.sleep(for: .milliseconds(10)) }
        _ = await editor.call("slashCommand", ["id": "divider", "from": 0, "to": 8])
        await editor.flush()
        #expect(editor.text == "---\n")
    }
}
#endif

// MARK: - Incremental Backlink & Tag Index

@Suite struct NoteLinkIndexTests {
    private func noteItem(id: UUID = UUID(), title: String, folderID: UUID? = nil, updatedAt: Date = Date(timeIntervalSince1970: 1_800_000_000)) -> ReaderItem {
        ReaderItem(
            id: id, kind: .note, title: title, collection: nil, mime: MarkdownText.mime,
            byteCount: 10, createdAt: updatedAt, updatedAt: updatedAt, listenPosition: 0, folderID: folderID
        )
    }

    @Test("WikiLinks extracts #tags outside code, URLs, front matter, and headings")
    func tagExtraction() {
        let markdown = """
        ---
        title: Macbeth Study
        # yaml comment should be ignored
        ---

        # Act One

        Ambition drives [[The Dagger]] #tragedy #act-1/scene_7.
        Check [link](https://example.com#section) and `inline #code` and C# notes.

        ```swift
        // #notATag
        ```

        More #Tragedy and #character_study notes.
        """
        let tags = WikiLinks.tags(in: markdown)
        #expect(tags == ["tragedy", "act-1/scene_7", "character_study"])
    }

    @Test("NoteLinkIndex indexes incrementally, resolves duplicate titles, and persists sealed snapshots")
    func incrementalAndEncryptedIndex() async throws {
        let folderA = UUID()
        let folderB = UUID()
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let targetNear = noteItem(title: "Method", folderID: folderA, updatedAt: now)
        let targetFar = noteItem(title: "Method", folderID: folderB, updatedAt: now.addingTimeInterval(120))
        let source = noteItem(title: "Chapter 1", folderID: folderA, updatedAt: now)
        let tagged = noteItem(title: "Field Notes", folderID: folderB, updatedAt: now)
        let items = [targetNear, targetFar, source, tagged]

        var contents: [UUID: String] = [
            targetNear.id: "# Method\n\nPrimary protocol #research",
            targetFar.id: "# Method\n\nAlternative protocol #draft",
            source.id: "See [[Method]] for steps. #research #chapter-1",
            tagged.id: "Observations from ridge. #fieldwork",
        ]

        let index = NoteLinkIndex()
        let firstSnapshot = contents
        let firstSync = try await index.sync(items: items) { firstSnapshot[$0] }
        #expect(firstSync.parsedCount == 4)

        // Second sync with unchanged dates re-reads zero notes.
        let secondSync = try await index.sync(items: items) { _ in
            Issue.record("Should not re-read unchanged note")
            return nil
        }
        #expect(secondSync.parsedCount == 0)

        // Duplicate-title disambiguation: source in folderA resolves to targetNear, not targetFar.
        let nearBacklinks = await index.backlinks(to: targetNear.id, in: items)
        #expect(nearBacklinks.map(\.item.id) == [source.id])
        let farBacklinks = await index.backlinks(to: targetFar.id, in: items)
        #expect(farBacklinks.isEmpty)

        // Tag summaries & filtering.
        let allTags = await index.tags(in: items)
        #expect(allTags.first?.key == "research")
        #expect(allTags.first?.count == 2)
        #expect(await index.notes(withTag: "#fieldwork", in: items).map(\.id) == [tagged.id])

        // Modify only `tagged` and remove `targetFar`: incremental sync reads only 1 note and purges 1.
        let updatedTagged = noteItem(id: tagged.id, title: tagged.title, folderID: folderB, updatedAt: now.addingTimeInterval(300))
        contents[tagged.id] = "Updated observations. #research"
        let reducedItems = [targetNear, source, updatedTagged]
        let thirdSnapshot = contents
        let thirdSync = try await index.sync(items: reducedItems) { thirdSnapshot[$0] }
        #expect(thirdSync.parsedCount == 1)
        #expect(thirdSync.removedCount == 1)
        #expect(await index.notes(withTag: "research", in: reducedItems).count == 3)

        // Encrypted persistence: blob on disk hides plaintext and fails under another key.
        let store = MemoryBlobStore()
        let key1 = try ContentRootKey.generate()
        let key2 = try ContentRootKey.generate()
        try await index.saveSealed(to: store, rootKey: key1)
        let sealed = try #require(try store.read(NoteLinkIndex.blobName))
        #expect(!String(decoding: sealed, as: UTF8.self).contains("research"))

        let restored = NoteLinkIndex(store: store, rootKey: key1)
        #expect(await restored.notes(withTag: "research", in: reducedItems).count == 3)

        let wrongKeyRestored = NoteLinkIndex(store: store, rootKey: key2)
        #expect(await wrongKeyRestored.tags(in: reducedItems).isEmpty)
    }

    @Test("ReaderModel+Index provides duplicate-title siblings and indexed tags")
    @MainActor
    func readerModelIndexIntegration() async throws {
        let model = ReaderModel(vault: try newVault(), listen: ListenController(engine: FakeSpeechEngine()))
        await model.newFolder("Thesis", in: nil)
        let thesis = try #require(model.library.folders.first)
        let a = try #require(await model.newNote(in: thesis.id))
        let b = try #require(await model.newNote(in: nil))
        let c = try #require(await model.newNote(in: thesis.id))

        #expect(await model.saveNote(a.id, title: "Outline", body: "Thesis outline #thesis"))
        #expect(await model.saveNote(b.id, title: "Outline", body: "Scratch outline #scratch"))
        #expect(await model.saveNote(c.id, title: "Chapter 1", body: "Follows [[Outline]] #thesis"))

        let currentA = try await model.currentItem(a.id)
        #expect(model.duplicateTitleSiblings(of: currentA).map(\.id) == [b.id])
        #expect(WikiLinks.duplicateTitleKeys(in: model.items) == [WikiLinks.titleKey("Outline")])
        #expect(WikiLinks.folderLabel(for: currentA, folders: model.library.folders) == "Thesis")

        let backlinksToA = try await model.indexedBacklinks(to: a.id)
        #expect(backlinksToA.map(\.item.id) == [c.id])
        #expect(try await model.indexedBacklinks(to: b.id).isEmpty)

        let tags = try await model.allTags()
        #expect(tags.first?.key == "thesis")
        #expect(tags.first?.count == 2)
    }
}

// MARK: - Listening Controls: Speed, Skips, Sleep Timer, Voices & Retry

private actor ToggleableVoice: VoiceSynthesizer {
    private(set) var prepareCalls = 0
    var shouldFailPrepare = true

    func setShouldFail(_ fail: Bool) {
        shouldFailPrepare = fail
    }

    func prepare() async throws {
        prepareCalls += 1
        if shouldFailPrepare {
            throw CancellationError()
        }
    }

    func speech(for text: String) async throws -> VoiceSpeech {
        VoiceSpeech(samples: [0.1, 0.2], marks: [])
    }
}

@MainActor
private final class MockVoiceOutput: VoiceOutput {
    var playedFraction = 0.0
    private(set) var playedCount = 0
    var onDone: (@MainActor @Sendable () -> Void)?

    func play(_ samples: [Float], rate: Double, onDone: @escaping @MainActor @Sendable () -> Void) throws {
        playedCount += 1
        self.onDone = onDone
    }

    func pause() {}
    func resume() {}
    func stop() {}
}

@MainActor
@Suite struct SpeechifyControlsTests {
    @Test("Listening speed persists in UserDefaults and restores onto ListenController")
    func speedPersistence() throws {
        let suite = "SpeedPersistenceTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(ListenPreferences.savedSpeed(in: defaults) == 1.0)
        ListenPreferences.saveSpeed(1.75, to: defaults)
        #expect(ListenPreferences.savedSpeed(in: defaults) == 1.75)

        let listen = ListenController(engine: FakeSpeechEngine())
        #expect(listen.speed == 1.0)
        ListenPreferences.applySavedSpeed(to: listen, defaults: defaults)
        #expect(listen.speed == 1.75)
    }

    @Test("Paragraph and chapter skips navigate accurately across ListenScript structure")
    func paragraphAndChapterSkips() throws {
        let text = """
        CHAPTER I.
        First paragraph sentence one. First paragraph sentence two.

        Second paragraph sentence one.

        CHAPTER II.
        Third paragraph sentence one. Third paragraph sentence two.
        """
        let skips = ListenSkips.headings(in: text, titles: ["CHAPTER I.", "CHAPTER II."])
        let script = ListenScript(text: text, skipping: skips)

        #expect(script.sentences.count == 5)
        #expect(script.paragraphStarts == [0, 2, 3])
        #expect(script.chapterStarts == [0, 3])

        let engine = FakeSpeechEngine()
        let listen = ListenController(engine: engine)
        listen.play(try #require(ListenTrack(id: UUID(), title: "Novel", script: script)))
        #expect(listen.hasChapters)
        #expect(listen.hasChapterBoundaries)
        #expect(listen.currentChapterIndex == 0)

        // Sentence 0 -> next paragraph -> sentence 2.
        listen.skipParagraph(by: 1)
        #expect(listen.sentence == 2)

        // Move to sentence 4 (mid-paragraph 3), skip paragraph back -> start of paragraph 3 (sentence 3).
        listen.jump(to: 4)
        #expect(listen.currentChapterIndex == 1)
        listen.skipParagraph(by: -1)
        #expect(listen.sentence == 3)

        // Skip paragraph back from start of paragraph 3 -> paragraph 2 (sentence 2).
        listen.skipParagraph(by: -1)
        #expect(listen.sentence == 2)

        // Chapter forward -> chapter 2 (sentence 3).
        listen.skipChapter(by: 1)
        #expect(listen.sentence == 3)
        #expect(listen.currentChapterIndex == 1)

        // Mid chapter 2 (sentence 4), chapter back -> start of chapter 2 (sentence 3).
        listen.jump(to: 4)
        listen.skipChapter(by: -1)
        #expect(listen.sentence == 3)

        // At start of chapter 2, chapter back -> chapter 1 (sentence 0).
        listen.skipChapter(by: -1)
        #expect(listen.sentence == 0)
    }

    @Test("Sleep timer pauses playback on timed expiry and on chapter boundary")
    func sleepTimerExpiry() async throws {
        let text = "CHAPTER I.\nOpening sentence.\nCHAPTER II.\nNext chapter sentence."
        let skips = ListenSkips.headings(in: text, titles: ["CHAPTER I.", "CHAPTER II."])
        let script = ListenScript(text: text, skipping: skips)

        let engine = FakeSpeechEngine()
        let listen = ListenController(engine: engine)
        listen.play(try #require(ListenTrack(id: UUID(), title: "Book", script: script)))
        #expect(!listen.isPaused)

        // Timed sleep timer expiry pauses automatically.
        let timer = ListenSleepTimer()
        timer.start(duration: .milliseconds(40), listen: listen)
        #expect(timer.isActive)
        for _ in 0..<50 where timer.isActive {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(listen.isPaused)
        #expect(!timer.isActive)

        // Resume and test End-of-Chapter sleep timer.
        listen.togglePause()
        #expect(!listen.isPaused)
        timer.start(.endOfChapter, listen: listen)
        #expect(timer.preset == .endOfChapter)
        #expect(timer.formattedRemaining == "End of ch.")

        // Advancing into Chapter II triggers automatic pause.
        listen.jump(to: 1)
        timer.observePlayback(listen: listen)
        #expect(listen.isPaused)
        #expect(!timer.isActive)
    }

    @Test("Available voices include am_michael and local AVSpeechSynthesisVoice options")
    func availableVoicesAndSelection() throws {
        let suite = "VoiceStoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let options = ListenVoiceOption.availableVoices(includeNatural: true)
        #expect(options.first?.id == ListenVoiceOption.naturalID)
        #expect(options.first?.isNatural == true)
        #expect(options.first?.name.contains("am_michael") == true)

        let store = ListenVoiceStore(defaults: defaults)
        #expect(store.selectedVoiceID == ListenVoiceOption.naturalID)
        if let systemVoice = options.first(where: { !$0.isNatural }) {
            store.selectVoice(systemVoice.id)
            let reloaded = ListenVoiceStore(defaults: defaults)
            #expect(reloaded.selectedVoiceID == systemVoice.id)
        }
    }

    @Test("Transient Kokoro load errors allow clean retry without restarting the app")
    func transientNaturalVoiceRetry() async throws {
        let suite = "NaturalRetryTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = ListenVoiceStore(defaults: defaults)
        let voice = ToggleableVoice()
        let output = MockVoiceOutput()
        let system = FakeSpeechEngine()
        let natural = NaturalSpeechEngine(synthesizer: voice, output: output)
        let voices = ListenVoices(system: system, natural: natural, store: store)

        // First attempt fails transiently and falls back to system voice.
        voices.speak("One.", speed: 1)
        for _ in 0..<100 where system.spoken.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(system.spoken == ["One."])
        #expect(await voice.prepareCalls == 1)
        #expect(store.naturalFailureNotice != nil)
        #expect(!store.isNaturalStorageFull)

        // Subsequent sentence during fallback does not keep hammering prepare().
        voices.speak("Two.", speed: 1)
        try await Task.sleep(for: .milliseconds(30))
        #expect(system.spoken == ["One.", "Two."])
        #expect(await voice.prepareCalls == 1)

        // Fix transient condition and retry without app restart: natural voice recovers and plays!
        await voice.setShouldFail(false)
        store.retryNaturalVoice()
        voices.speak("Three.", speed: 1)
        for _ in 0..<100 where output.playedCount == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await voice.prepareCalls >= 2)
        #expect(output.playedCount == 1)
        #expect(store.naturalFailureNotice == nil)
    }
}

extension SpeechifyControlsTests {
    @Test func retryRestartsTheFailedSentenceAtUnchangedSpeed() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ListenVoiceStore(defaults: defaults)
        let voice = ToggleableVoice(), output = MockVoiceOutput(), system = FakeSpeechEngine()
        let voices = ListenVoices(system: system, natural: NaturalSpeechEngine(synthesizer: voice, output: output), store: store)
        let listen = ListenController(engine: voices)
        let track = try #require(ListenTrack(id: UUID(), title: "Winter", text: "Wind came first."))
        listen.play(track)
        for _ in 0..<100 where system.spoken.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(store.naturalFailureNotice != nil)
        #expect(system.spoken == ["Wind came first."])
        await voice.setShouldFail(false)
        store.retryNaturalVoice()
        listen.voiceChanged()
        for _ in 0..<100 where output.playedCount == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(output.playedCount == 1)
        #expect(listen.current == track)
        #expect(listen.sentence == 0)
        #expect(store.naturalFailureNotice == nil)
        listen.stop()
    }
}

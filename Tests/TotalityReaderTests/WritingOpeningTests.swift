import Foundation
import Testing
import TotalityCore
import WebKit
@testable import TotalityReader

@Suite("The words that stand in for the writing page")
struct DocWordsTests {
    @Test("One line of the doc is one line here, each what the page makes of it")
    func lines() {
        let text = """
            For the [[Uintas trip]].

            #winter #gear
            ## Shared
            - [x] Spare stove
            - [ ] Two ropes
            - First aid
            2. Then
            > A quote
            ---
            ```
            # not a heading
            ```
            """
        let lines = DocLine.lines(text)
        #expect(lines.count == text.split(separator: "\n", omittingEmptySubsequences: false).count)
        #expect(lines.map(\.kind) == [
            .text, .blank, .tags(["#winter", "#gear"]), .heading(2), .task(done: true), .task(done: false), .bullet,
            .numbered("2."), .quote, .rule, .code, .code, .code,
        ])
        #expect(lines[11].words == "# not a heading")
    }

    @MainActor @Test("The words read as they do on the page, without the marks that only format")
    func words() {
        func read(_ line: String) -> String {
            String(DocWords.attributed(DocLine.inline(line, notes: ["a": 1]), size: 18, face: .sans).characters)
        }
        #expect(read("**Bold** and [[Dawn hike|the hike]]") == "Bold and the hike")
        #expect(read("Ask @[Dana](totality:person/dana) now[^a] #winter") == "Ask @Dana now1 #winter")
        #expect(read("See [the map](https://example.com) `**kept**` {#sec:x}") == "See the map **kept**")
        #expect(read("[@smith2020] says") == "(smith2020) says")
    }

    @MainActor @Test("Only a web address can be followed in words someone else may have written")
    func links() {
        let styled = DocWords.attributed(
            DocLine.inline("[a](https://example.com) [b](file:///etc) [[c]] @[d](totality:person/d)"), size: 18, face: .sans
        )
        #expect(styled.runs.compactMap(\.link).map(\.absoluteString) == ["https://example.com"])
    }
}

@Suite("Opening a doc", .serialized)
@MainActor
struct WritingOpeningTests {
    private func rules() -> WritingRules {
        WritingRules(directory: FileManager.default.temporaryDirectory.appendingPathComponent("WritingRulesTests-\(UUID())"))
    }

    private func waitUntil(_ done: () -> Bool) async throws {
        for _ in 0..<800 where !done() { try await Task.sleep(for: .milliseconds(25)) }
    }

    private func ready(_ editor: WritingEditorController, _ text: String, readOnly: Bool = false) async throws -> WKWebView {
        editor.load(text, readOnly: readOnly)
        await editor.start()
        let view = try #require(editor.webView)
        view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        try await waitUntil { editor.phase == .ready }
        #expect(editor.phase == .ready)
        return view
    }

    private func value(_ view: WKWebView, _ script: String) async throws -> String {
        "\(try await view.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page) ?? "nil")"
    }

    @Test("The page gets the app's fonts as bytes, and its policy still lets it load none")
    func fonts() async throws {
        #expect(WritingPage.fonts.count == 5)
        #expect(WritingPage.policy(script: "x").contains("font-src 'none'"))
        let view = try await ready(WritingEditorController(rules: rules()), "# One\n\nTwo")
        #expect(try await value(view, "return [...document.fonts].filter((f) => f.status === 'loaded').length") == "5")
        #expect(try await value(view, "return getComputedStyle(document.querySelector('.cm-tl-h1')).fontFamily").contains("TLGeistSerif"))
        #expect(try await value(view, "return getComputedStyle(document.querySelector('.cm-editor')).fontFamily").hasPrefix("TLGeist,"))
    }

    @Test("A tag in the words is a tag there, and tapping it says which")
    func tags() async throws {
        let editor = WritingEditorController(rules: rules())
        var tapped: [String] = []
        editor.onTag = { tapped.append($0) }
        let view = try await ready(editor, "Pack #winter gear `#not`\n- [ ] Box")
        #expect(try await value(view, "return [...document.querySelectorAll('.cm-tl-tag')].map((t) => t.textContent).join()") == "#winter")
        #expect(try await value(view, "return document.querySelector('.cm-tl-task').getAttribute('role')") == "checkbox")
        _ = try await value(view, "document.querySelector('.cm-tl-tag').click()")
        try await waitUntil { !tapped.isEmpty }
        #expect(tapped == ["winter"])
        #expect(WritingMessage.parse(["type": "tag", "tag": "a b"]) == nil)
    }

    @Test("A page kept ready is handed out once, carries nothing from the doc before, and is let go on sign-out")
    func warm() async throws {
        let pool = WritingPagePool.shared
        ReaderWritingPages.signedOut()
        #expect(!pool.hasSpare)
        await pool.warm()
        let kept = try #require(pool.spareView)

        let first = WritingEditorController()
        let firstView = try await ready(first, "The first doc")
        #expect(firstView === kept)
        await pool.warm()
        let second = WritingEditorController()
        let secondView = try await ready(second, "The second doc")
        #expect(firstView !== secondView)
        #expect(await second.currentMarkdown() == "The second doc")
        _ = await second.call("undo")
        #expect(await second.currentMarkdown() == "The second doc")

        await pool.warm()
        ReaderWritingPages.signedOut()
        #expect(!pool.hasSpare && pool.take() == nil)
    }

    @Test("Someone who may only read can't type, and a link still opens")
    func readOnly() async throws {
        let view = try await ready(WritingEditorController(rules: rules()), "Read [[Dawn hike]]", readOnly: true)
        #expect(try await value(view, "return document.querySelector('.cm-content').getAttribute('contenteditable')") == "false")
        #expect(try await value(view, "return document.querySelector('.cm-tl-wiki').getAttribute('role')") == "link")
    }
}

import Foundation
import Testing
import SwiftUI
import TotalityUI
import TotalityCore
import WebKit
#if os(iOS)
import UIKit
#endif
@testable import TotalityReader

@Suite("The words that stand in for the writing page")
struct DocWordsTests {
    @Test("The title lists only extra article tags, once, regardless of case")
    func extraTags() {
        var article = ArticleDraft()
        article.tags = "#Winter, UINTAS uintas gear"
        #expect(WritingTags.underTitle(article, text: "Pack #winter and `#gear`") == ["uintas", "gear"])
        #expect(WritingTags.underTitle(nil, text: "#winter") == [])
    }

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

    @MainActor @Test("Source mode keeps blank lines and formatting while the page starts")
    func rawLines() {
        let lines = DocWords.sourceLines("## Gear\r\n\r\n- [ ] Rope\n")
        #expect(lines.map(\.words) == ["## Gear", "", "- [ ] Rope", ""])
        #expect(lines.allSatisfy { $0.kind == .code })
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

    @MainActor @Test("The preview keeps completed words legible and underlines the raised footnote number")
    func taskAndFootnoteStyle() {
        let done = DocWords.attributed("Spare stove", size: 18, face: .sans, secondary: true)
        #expect(done.foregroundColor == Theme.current.textSecondary.color)
        #expect(done.strikethroughStyle == nil)
        let marker = DocWords.attributed(DocLine.inline("[^a]", notes: ["a": 1]), size: 18, face: .sans)
        #expect(String(marker.characters) == "1")
        #expect(marker.underlineStyle == .single)
        #expect((marker.baselineOffset ?? 0) > 0)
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
        let view = try await ready(WritingEditorController(rules: rules()), "# One\n\nTwo\n\n## Second\n\n### Third")
        #expect(try await value(view, "return [...document.fonts].filter((f) => f.status === 'loaded').length") == "5")
        #expect(try await value(view, "return getComputedStyle(document.querySelector('.cm-tl-h1')).fontFamily").contains("TLGeistSerif"))
        #expect(try await value(view, "return getComputedStyle(document.querySelector('.cm-editor')).fontFamily").hasPrefix("TLGeist,"))
        #expect(try await value(view, "return getComputedStyle(document.querySelector('.cm-content')).fontFamily").hasPrefix("TLGeist,"))
        #expect(try await value(view, "return getComputedStyle(document.querySelector('.cm-tl-h2')).fontFamily").contains("TLGeistSerif"))
        #expect(try await value(view, "return getComputedStyle(document.querySelector('.cm-tl-h3')).fontFamily").hasPrefix("TLGeist,"))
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

    @Test("Pressure drops the spare and finishing another page does not recreate it")
    func memoryPressure() async throws {
        let pool = WritingPagePool.shared
        pool.empty()
        await pool.warm()
        #expect(pool.hasSpare)
        #if os(iOS)
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        #else
        pool.empty()
        #endif
        await pool.refill()
        #expect(!pool.hasSpare)
    }

    @Test("Someone who may only read can't type, and a link still opens")
    func readOnly() async throws {
        let view = try await ready(WritingEditorController(rules: rules()), "Read [[Dawn hike]]", readOnly: true)
        #expect(try await value(view, "return document.querySelector('.cm-content').getAttribute('contenteditable')") == "false")
        #expect(try await value(view, "return document.querySelector('.cm-tl-wiki').getAttribute('role')") == "link")
    }

    @Test("A read-only selection crosses the bridge and a tap follows the link without editing")
    func selectedPassage() async throws {
        let editor = WritingEditorController(rules: rules())
        var followed = ""
        editor.onWikiLink = { title, _ in followed = title }
        let text = "Take the rope.\n\nSee [[Dawn hike]]\n\n- [ ] Stove"
        let view = try await ready(editor, text, readOnly: true)
        _ = try await value(view, """
            const node = document.querySelector('.cm-line').firstChild;
            window.getSelection().setBaseAndExtent(node, 9, node, 13);
            """)
        let selection = await editor.selection()
        let picked = try #require(selection)
        #expect(picked.text == "rope")
        let held = try #require(ReaderMark.held(.highlight, over: NSRange(location: picked.from, length: picked.to - picked.from), in: editor.text))
        #expect(held.anchor?.quote == "rope")
        _ = try await value(view, """
            document.querySelector('.cm-tl-wiki').click();
            document.querySelector('.cm-tl-task').click();
            """)
        try await waitUntil { !followed.isEmpty }
        #expect(followed == "Dawn hike")
        #expect(await editor.currentMarkdown() == text)
    }

    @Test("A plain tap on a read-only web link reaches the app's URL handler")
    func readOnlyURL() async throws {
        let editor = WritingEditorController(rules: rules())
        var opened: URL?
        editor.onOpen = { opened = $0 }
        let view = try await ready(editor, "See [the map](https://example.com/map)", readOnly: true)
        _ = try await value(view, """
            const link = [...document.querySelectorAll('.cm-tl-link')].find(x => x.textContent.includes('map'));
            const rect = link.getBoundingClientRect();
            link.dispatchEvent(new MouseEvent('click', { bubbles: true, clientX: rect.left + rect.width / 2,
                clientY: rect.top + rect.height / 2 }));
            """)
        try await waitUntil { opened != nil }
        #expect(opened?.absoluteString == "https://example.com/map")
    }

    @Test("A round checkbox has a 44 point target and toggles the saved marker")
    func checkTask() async throws {
        let editor = WritingEditorController(rules: rules())
        let view = try await ready(editor, "Gear\n\n- [ ] Stove")
        let shape = try await value(view, """
            const box = document.querySelector('.cm-tl-task');
            const style = getComputedStyle(box);
            const hit = getComputedStyle(box, '::before');
            return [style.borderRadius, parseFloat(hit.width) >= 44, parseFloat(hit.height) >= 44,
                    box.getAttribute('aria-checked')].join();
            """)
        #expect(shape == "50%,true,true,false")
        _ = try await value(view, "document.querySelector('.cm-tl-task').click()")
        #expect(await editor.currentMarkdown() == "Gear\n\n- [x] Stove")
    }

    #if DEBUG
    @Test("The opening preview and editor both show the parking block, one heading and a footnote")
    func packingPreview() async throws {
        let block = ReaderModel.sampleBlock
        let text = ReaderModel.writingSampleText
        let lines = DocLine.lines(text)
        #expect(lines.filter { $0.kind == .synced(room: block.room) }.count == 1)
        #expect(lines.filter { $0.kind == .heading(2) }.map(\.words) == ["Shared"])
        #expect(lines.last?.words.contains("[1](tl-note:)") == true)
        let editor = WritingEditorController(rules: rules())
        let view = try await ready(editor, text)
        _ = await editor.call("syncedInfo", [block.room: ["name": block.name, "text": block.text, "state": "ready"]])
        #expect(try await value(view, "return document.querySelector('.cm-tl-synced-body').textContent") == block.text)
        #expect(try await value(view, "return document.querySelector('.cm-tl-noteref').textContent") == "1")
        let appearance = try await value(view, """
            const style = selector => getComputedStyle(document.querySelector(selector));
            const probe = document.createElement('span');
            document.body.appendChild(probe);
            const token = name => {
                probe.style.color = 'var(--tl-' + name + ')';
                return getComputedStyle(probe).color;
            };
            return [style('.cm-tl-synced').borderLeftColor === token('plum'),
                    style('.cm-tl-task[aria-checked=true]').backgroundColor === token('gold'),
                    style('.cm-tl-task[aria-checked=false]').borderLeftColor === token('teal'),
                    style('.cm-tl-done').color === token('text2'),
                    style('.cm-tl-noteref').textDecorationLine,
                    style('.cm-tl-done').textDecorationLine].join();
            """)
        #expect(appearance == "true,true,true,true,underline,none")
    }

    @Test("Packing notes show one tag, both links and Dana's name")
    func sampleWords() async throws {
        let view = try await ready(WritingEditorController(rules: rules()), ReaderModel.writingSampleText)
        #expect(try await value(view, "return document.querySelectorAll('.cm-tl-tag').length") == "1")
        #expect(try await value(view, "return [...document.querySelectorAll('.cm-tl-wiki')].filter(x => getComputedStyle(x).textDecorationLine.includes('underline')).length") == "2")
        let words = try await value(view, "return document.querySelector('.cm-content').innerText")
        #expect(words.contains("@Dana") && !words.contains("?Dana") && !words.contains("Dana ()"))
    }
    #endif

}

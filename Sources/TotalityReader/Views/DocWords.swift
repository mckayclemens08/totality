import SwiftUI
import TotalityCore
import TotalityUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// A doc's words as the writing page lays them out, drawn natively: they're on screen at once, and the page
/// takes their place without anything moving. One line of the doc is one line here, as in the page, and the
/// marks that only format are hidden. Private, shared and group docs all wait behind this.
struct DocLine: Equatable {
    enum Kind: Equatable {
        case blank, text, bullet, quote, rule, code, table
        case heading(Int)
        case task(done: Bool)
        case numbered(String)
        case noteDefinition(String)
        case photo(address: String, alt: String)
        case synced(room: String)
        /// A line that's only tags, which reads as a row of them.
        case tags([String])
    }

    var kind: Kind
    var words: String = ""

    /// The doc, line by line, with what each line is.
    static func lines(_ text: String) -> [DocLine] {
        var raw = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if raw.isEmpty { raw = [""] }
        var lines: [DocLine] = []
        var fence: String?
        var frontEnd = -1
        if raw.first == "---", let close = raw.dropFirst().firstIndex(where: { $0 == "---" || $0 == "..." }) { frontEnd = close }
        var notes: [String: Int] = [:]
        for line in raw {
            for match in line.matches(of: /\[\^([^\]\s]+)\]/) where notes[String(match.1)] == nil { notes[String(match.1)] = notes.count + 1 }
        }
        var skipUntil = 0
        for (index, line) in raw.enumerated() {
            if index < skipUntil { continue }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if index <= frontEnd {
                lines.append(DocLine(kind: .code, words: line))
            } else if let open = fence {
                if trimmed.hasPrefix(open) { fence = nil }
                lines.append(DocLine(kind: .code, words: line))
            } else if line == "```totality-synced", index + 2 < raw.count,
                      index == 0 || raw[index - 1].trimmingCharacters(in: .whitespaces).isEmpty,
                      index + 3 == raw.count || raw[index + 3].trimmingCharacters(in: .whitespaces).isEmpty,
                      let room = SyncedBlockText.referencedRoom(raw[index...index + 2].joined(separator: "\n")) {
                lines.append(DocLine(kind: .synced(room: room)))
                skipUntil = index + 3
            } else if let marker = trimmed.firstMatch(of: /^(`{3,}|~{3,})/) {
                fence = String(marker.1)
                lines.append(DocLine(kind: .code, words: line))
            } else if trimmed.isEmpty {
                lines.append(DocLine(kind: .blank))
            } else if let heading = line.wholeMatch(of: /(#{1,6})\s+(.*)/) {
                lines.append(DocLine(kind: .heading(heading.1.count), words: inline(String(heading.2), notes: notes)))
            } else if trimmed.wholeMatch(of: /(?:-\s*){3,}|(?:\*\s*){3,}|(?:_\s*){3,}/) != nil {
                lines.append(DocLine(kind: .rule))
            } else if let task = line.wholeMatch(of: /\s*[-*+]\s+\[([ xX])\](?:\s+(.*))?/) {
                lines.append(DocLine(kind: .task(done: task.1 != " "), words: inline(String(task.2 ?? ""), notes: notes)))
            } else if let bullet = line.wholeMatch(of: /\s*[-*+]\s+(.*)/) {
                lines.append(DocLine(kind: .bullet, words: inline(String(bullet.1), notes: notes)))
            } else if let item = line.wholeMatch(of: /\s*(\d{1,9}[.)])\s+(.*)/) {
                lines.append(DocLine(kind: .numbered(String(item.1)), words: inline(String(item.2), notes: notes)))
            } else if let quote = line.wholeMatch(of: /\s*>\s?(.*)/) {
                lines.append(DocLine(kind: .quote, words: inline(String(quote.1), notes: notes)))
            } else if let photo = trimmed.wholeMatch(of: /!\[([^\]]*)\]\(([^)\s]+)\)/) {
                lines.append(DocLine(kind: .photo(address: String(photo.2), alt: String(photo.1))))
            } else if trimmed.hasPrefix("|") {
                lines.append(DocLine(kind: .table, words: line))
            } else if let note = line.wholeMatch(of: /\[\^([^\]\s]+)\]:\s?(.*)/) {
                let number = notes[String(note.1)].map(String.init) ?? String(note.1)
                lines.append(DocLine(kind: .noteDefinition(number + "."), words: inline(String(note.2), notes: notes)))
            } else if trimmed.split(separator: " ").allSatisfy({ $0.wholeMatch(of: /#[A-Za-z_][A-Za-z0-9_\/-]{0,63}/) != nil }) {
                lines.append(DocLine(kind: .tags(trimmed.split(separator: " ").map(String.init))))
            } else {
                lines.append(DocLine(kind: .text, words: inline(line, notes: notes)))
            }
        }
        return lines
    }

    /// The words of one line as Markdown the system can read, with what only the writing page knows (links
    /// between docs, notes, mentions, citations, tags) turned into links that say what they are.
    static func inline(_ line: String, notes: [String: Int] = [:]) -> String {
        // Code stays exactly as typed.
        var out = ""
        var rest = Substring(line)
        while let code = rest.firstMatch(of: /(`+)[^`]*\1/) {
            out += prose(String(rest[rest.startIndex..<code.range.lowerBound]), notes: notes)
            out += rest[code.range]
            rest = rest[code.range.upperBound...]
        }
        return out + prose(String(rest), notes: notes)
    }

    private static func prose(_ words: String, notes: [String: Int]) -> String {
        words
            .replacing(/\s?\{#[^}\n]*\}/, with: "")
            .replacing(/\[\[([^\[\]\n]*)\]\]/) { match in
                let inside = String(match.1)
                let parts = inside.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                let target = (parts[0].split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first).map(String.init) ?? ""
                let shown = parts.count > 1 && !parts[1].isEmpty ? parts[1]
                    : parts[0].hasPrefix("#") ? String(parts[0].dropFirst()) : parts[0].replacingOccurrences(of: "#", with: " › ")
                let key = target.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
                return "[\(shown)](tl-wiki:\(key))"
            }
            .replacing(/@\[([^\]]*)\]\((totality:person\/[^)\s]*)\)/) { "[@\($0.1)](\($0.2))" }
            .replacing(/\[\^([^\]\s]+)\]/) { "[\(notes[String($0.1)].map(String.init) ?? "?")](tl-note:)" }
            .replacing(/\[(?:[^\]]*?)-?@([A-Za-z0-9_:.\-]+)[^\]]*\](?!\()/) { "(\($0.1))" }
            .replacing(/(^|[\s(\[,;])#([A-Za-z_][A-Za-z0-9_\/-]{0,63})/) { "\($0.1)[#\($0.2)](tl-tag:)" }
    }
}

struct DocWords: View {
    let text: String
    var settings = WritingSettings()
    var photos: [NotePhoto] = []
    /// Every doc's title, so a link that leads nowhere yet is dashed as on the page. Nil when not known.
    var docs: [String]? = nil
    /// What stands where a synced block is referred to.
    var synced: ((String) -> AnyView)? = nil

    @ScaledMetric(relativeTo: .body) private var unit: CGFloat = 1

    private var size: CGFloat { 17 * WritingType.bodyScale * unit }

    private var isBare = false

    init(
        text: String, settings: WritingSettings = WritingSettings(), photos: [NotePhoto] = [], docs: [String]? = nil,
        synced: ((String) -> AnyView)? = nil
    ) {
        self.text = text
        self.settings = settings
        self.photos = photos
        self.docs = docs
        self.synced = synced
    }

    /// One block of a doc inside a list of them, with no margins of its own.
    static func paragraph(_ text: String) -> some View {
        var words = DocWords(text: text)
        words.isBare = true
        return words.textSelection(.enabled)
    }

    var body: some View {
        let lines = settings.sourceMode ? Self.sourceLines(text) : DocLine.lines(text)
        let known = docs.map { Set($0.map(WikiLinks.titleKey)) }
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(lines.indices, id: \.self) { index in
                row(lines[index], known: known)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, isBare ? 0 : Space.s4)
        .padding(.top, isBare ? 0 : Space.s2)
        // The reading width of the page.
        .frame(maxWidth: Space.s8 * 10 + Space.s4 * 2)
        .frame(maxWidth: .infinity)
    }

    static func sourceLines(_ text: String) -> [DocLine] {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { DocLine(kind: .code, words: String($0)) }
    }

    private var face: Typeface.WritingFace {
        settings.sourceMode ? .mono : settings.serif ? .systemSerif : .sans
    }

    @ViewBuilder private func row(_ line: DocLine, known: Set<String>?) -> some View {
        let theme = Theme.current
        switch line.kind {
        case .blank:
            boxed(Text(" "), size: size)
        case .text:
            boxed(styled(line.words, size: size, known: known), size: size)
        case .heading(let level):
            let scaled = size * WritingType.headingScales[level - 1]
            let heading: Typeface.WritingFace = level <= 2 ? .heading : (level == 3 ? .sans : face)
            boxed(
                styled(line.words, size: scaled, face: heading, bold: heading != .heading, secondary: level > 4, known: known),
                size: scaled, face: heading, height: WritingType.headingLineHeight
            )
            .padding(.top, WritingType.headingSpace[level - 1])
            .accessibilityAddTraits(.isHeader)
        case .task(let done):
            HStack(alignment: .center, spacing: size * 0.5) {
                Image(systemName: done ? "checkmark.circle.fill" : "circle")
                    .resizable()
                    .frame(width: size * 1.3, height: size * 1.3)
                    .foregroundStyle((done ? theme.gold : theme.teal).color)
                    .accessibilityLabel(done ? "Done" : "Not done")
                boxed(styled(line.words, size: size, secondary: done, known: known), size: size)
            }
            .frame(minHeight: Metric.headerButton)
        case .bullet:
            hung("•", line.words, known: known)
        case .numbered(let number):
            hung(number, line.words, known: known)
        case .noteDefinition(let number):
            boxed(Text(number + " ") + styled(line.words, size: size * 0.9, secondary: true, known: known), size: size * 0.9)
        case .quote:
            boxed(styled(line.words, size: size, secondary: true, known: known), size: size)
                .padding(.leading, Space.s4)
                .padding(.trailing, Space.s3)
                .background(theme.highlight.color)
        case .rule:
            boxed(Text(" "), size: size)
                .overlay { theme.shadowDark.color.frame(height: Space.hairline) }
                .accessibilityHidden(true)
        case .code, .table:
            boxed(Text(line.words.isEmpty ? " " : line.words).font(Typeface.writing(size * 0.9, .mono)), size: size * 0.9, face: .mono)
                .foregroundStyle(theme.textPrimary.color)
                .padding(.leading, settings.sourceMode ? 0 : Space.s3)
                .background(settings.sourceMode ? Color.clear : theme.highlight.color)
        case .photo(let address, let alt):
            if let photo = photos.first(where: { $0.address == address }), let picture = Self.picture(photo.data) {
                picture.image.resizable().aspectRatio(contentMode: .fit)
                    .frame(maxWidth: picture.width)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.sm))
                    .accessibilityLabel(alt.isEmpty ? "Photo" : alt)
            } else {
                boxed(Text(alt.isEmpty ? "Photo" : alt).font(Typeface.writing(size * 0.9, face)), size: size)
                    .foregroundStyle(theme.textSecondary.color)
            }
        case .synced(let room):
            if let synced { synced(room) } else { boxed(Text(" "), size: size) }
        case .tags(let tags):
            HStack(spacing: Space.s2) {
                ForEach(tags.indices, id: \.self) { index in
                    Text(tags[index])
                        .font(Typeface.writing(size * 0.8, .sans, bold: true))
                        .foregroundStyle(theme.textPrimary.color)
                        .padding(.horizontal, size * 0.6)
                        .padding(.vertical, size * 0.15)
                        .background(theme.chip.color, in: Capsule())
                }
            }
            .frame(minHeight: size * WritingType.lineHeight)
        }
    }

    private func hung(_ marker: String, _ words: String, known: Set<String>?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(marker)
                .font(Typeface.writing(size, face))
                .foregroundStyle(Theme.current.textSecondary.color)
                .frame(minWidth: size * 1.25, alignment: .leading)
            boxed(styled(words, size: size, known: known), size: size)
        }
    }

    /// The page's line box: its height is a multiple of the type size, with the spare shared above and below.
    private func boxed(_ words: Text, size: CGFloat, face: Typeface.WritingFace? = nil, height: CGFloat = WritingType.lineHeight) -> some View {
        let spare = max(0, size * height - Typeface.writingLineHeight(size, face ?? self.face))
        return words
            .lineSpacing(spare)
            .padding(.vertical, spare / 2)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func styled(
        _ markdown: String, size: CGFloat, face: Typeface.WritingFace? = nil, bold: Bool = false, secondary: Bool = false,
        struck: Bool = false, known: Set<String>?
    ) -> Text {
        Text(Self.attributed(markdown, size: size, face: face ?? self.face, bold: bold, secondary: secondary, struck: struck, known: known))
    }

    static func attributed(
        _ markdown: String, size: CGFloat, face: Typeface.WritingFace, bold: Bool = false, secondary: Bool = false,
        struck: Bool = false, known: Set<String>? = nil
    ) -> AttributedString {
        let theme = Theme.current
        var styled = (try? AttributedString(markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(markdown)
        styled.foregroundColor = (secondary ? theme.textSecondary : theme.textPrimary).color
        for run in styled.runs {
            let intent = run.inlinePresentationIntent ?? []
            let code = intent.contains(.code)
            styled[run.range].font = Typeface.writing(
                code ? size * 0.9 : size, code ? .mono : face,
                bold: bold || intent.contains(.stronglyEmphasized), italic: intent.contains(.emphasized)
            )
            // The page's own type only: the system would swap in its font for a run it styles itself.
            styled[run.range].inlinePresentationIntent = nil
            if code { styled[run.range].backgroundColor = theme.highlight.color }
            if struck || intent.contains(.strikethrough) { styled[run.range].strikethroughStyle = .single }
            guard let link = run.link else { continue }
            switch link.scheme?.lowercased() {
            case "http", "https", "mailto":
                styled[run.range].underlineStyle = .single
            case "tl-wiki":
                styled[run.range].link = nil
                let title = link.absoluteString.dropFirst("tl-wiki:".count).removingPercentEncoding ?? ""
                let missing = !title.isEmpty && known.map { !$0.contains(WikiLinks.titleKey(title)) } == true
                styled[run.range].underlineStyle = missing ? Text.LineStyle(pattern: .dash) : .single
                if missing { styled[run.range].foregroundColor = theme.textSecondary.color }
            case "tl-tag":
                styled[run.range].link = nil
                styled[run.range].font = Typeface.writing(size * 0.8, .sans, bold: true)
                styled[run.range].backgroundColor = theme.chip.color
            case "tl-note":
                styled[run.range].underlineStyle = .single
                styled[run.range].link = nil
                styled[run.range].font = Typeface.writing(size * 0.75, face)
                styled[run.range].baselineOffset = size * 0.35
            case "totality":
                styled[run.range].link = nil
                if link.absoluteString.hasPrefix("totality:person/") {
                    styled[run.range].font = Typeface.writing(size, face, bold: true)
                } else {
                    styled[run.range].underlineStyle = .single
                }
            default:
                // Someone else may have written this, so nothing else stays tappable.
                styled[run.range].link = nil
            }
        }
        return styled
    }

    private static func picture(_ data: Data) -> (image: Image, width: CGFloat)? {
        #if canImport(UIKit)
        guard let image = UIImage(data: data) else { return nil }
        return (Image(uiImage: image), image.size.width)
        #else
        guard let image = NSImage(data: data) else { return nil }
        return (Image(nsImage: image), image.size.width)
        #endif
    }
}

/// The words on their own, scrolled to where the page will open.
struct DocWordsPage<Footer: View>: View {
    let words: DocWords
    /// How far down the doc was, from 0 to 1.
    var scroll: Double = 0
    /// The person tapped the words, wanting to type.
    var onTap: (() -> Void)? = nil
    @ViewBuilder var footer: () -> Footer

    var body: some View {
        GeometryReader { space in
            ScrollView {
                VStack(spacing: 0) {
                    words
                        .accessibilityIdentifier("reader.words")
                        .onAppear { WritingTiming.mark("words") }
                    footer()
                }
                .padding(.bottom, Space.s8 * 2)
                .frame(minHeight: space.size.height, alignment: .top)
                .contentShape(Rectangle())
                .onTapGesture { onTap?() }
                .accessibilityAction(named: "Edit document") { onTap?() }
            }
            .defaultScrollAnchor(UnitPoint(x: 0, y: scroll))
        }
    }
}

extension DocWordsPage where Footer == EmptyView {
    init(words: DocWords, scroll: Double = 0, onTap: (() -> Void)? = nil) {
        self.init(words: words, scroll: scroll, onTap: onTap) { EmptyView() }
    }
}

/// The writing page with the doc's words standing in its place until it's ready.
struct WritingSurface: View {
    let editor: WritingEditorController
    /// Nil when the words aren't here yet.
    let words: DocWords?
    var scroll: Double = 0

    var body: some View {
        let ready = editor.phase == .ready && words != nil
        ZStack(alignment: .top) {
            WritingEditorView(controller: editor, webView: editor.webView)
                .opacity(ready ? 1 : 0)
                .accessibilityHidden(!ready)
            if !ready {
                if let words {
                    DocWordsPage(words: words, scroll: scroll) { editor.focusWhenReady() }
                } else {
                    ProgressView()
                        .accessibilityLabel("Opening doc")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }
}

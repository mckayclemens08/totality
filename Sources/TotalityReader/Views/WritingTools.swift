import SwiftUI
import TotalityCore
import TotalityUI

/// Find and replace, drawn natively above the page. The page highlights every match.
struct WritingFindBar: View {
    let controller: WritingEditorController
    let onClose: () -> Void

    @State private var query = ""
    @State private var replacement = ""
    @State private var showsReplace = false
    @State private var caseSensitive = false
    @FocusState private var queryFocused: Bool

    var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s2) {
            HStack(spacing: Space.s2) {
                HStack(spacing: Space.s2) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(theme.textSecondary.color)
                        .accessibilityHidden(true)
                    TextField("Find in doc", text: $query, prompt: .prompt("Find in doc"))
                        .focused($queryFocused)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .submitLabel(.search)
                        .onSubmit { step("findNext") }
                    Text(Self.position(controller.matches, hasQuery: !query.isEmpty))
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .monospacedDigit()
                }
                .raisedField()
                ToolbarIcon("Previous match", systemImage: "chevron.up", isEnabled: controller.matches.count > 0) { step("findPrevious") }
                ToolbarIcon("Next match", systemImage: "chevron.down", isEnabled: controller.matches.count > 0) { step("findNext") }
            }
            if showsReplace {
                HStack(spacing: Space.s2) {
                    TextField("Replace with", text: $replacement, prompt: .prompt("Replace with"))
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .raisedField()
                    HeaderPill("Replace") { step("replace") }
                        .disabled(controller.matches.count == 0)
                    HeaderPill("All") { step("replaceAll") }
                        .disabled(controller.matches.count == 0)
                }
            }
            HStack(spacing: Space.s2) {
                FilterPill("Match case", isSelected: caseSensitive) { caseSensitive.toggle() }
                FilterPill("Replace", isSelected: showsReplace) { showsReplace.toggle() }
                Spacer(minLength: 0)
                HeaderPill("Done", action: close)
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s2)
        .onAppear { queryFocused = true }
        .task(id: [query, replacement, caseSensitive ? "1" : "0"]) {
            await controller.find(query, replacement: replacement, caseSensitive: caseSensitive)
        }
    }

    /// "3 of 12", or how many there are before one is selected.
    nonisolated static func position(_ matches: WritingMatches, hasQuery: Bool) -> String {
        guard hasQuery else { return "" }
        if matches.count == 0 { return "None" }
        if matches.current == 0 { return matches.count == 1 ? "1 match" : "\(matches.count.formatted()) matches" }
        return "\(matches.current.formatted()) of \(matches.count.formatted())"
    }

    private func step(_ command: String) {
        Task { await controller.findStep(command) }
    }

    private func close() {
        controller.closeFind()
        onClose()
    }
}

/// The doc's headings. A tap goes there, and a heading's chevron folds its section on the page.
struct WritingOutline: View {
    let headings: [WritingHeading]
    let onJump: (WritingHeading) -> Void
    let onFold: (WritingHeading) -> Void
    let onClose: () -> Void

    @State private var folded: Set<Int> = []

    var body: some View {
        let theme = Theme.current
        Group {
            if headings.isEmpty {
                ReaderMessage(
                    systemImage: "list.bullet.indent",
                    title: "No headings yet"
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Space.s1) {
                        ForEach(headings) { heading in
                            HStack(spacing: Space.s2) {
                                Button {
                                    onJump(heading)
                                } label: {
                                    Text(heading.text.isEmpty ? "Untitled heading" : heading.text)
                                        .font(heading.level == 1 ? Typeface.headline : Typeface.body)
                                        .foregroundStyle(heading.level <= 2 ? theme.textPrimary.color : theme.textSecondary.color)
                                        .lineLimit(2)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                Button {
                                    if folded.contains(heading.from) { folded.remove(heading.from) } else { folded.insert(heading.from) }
                                    onFold(heading)
                                } label: {
                                    Image(systemName: folded.contains(heading.from) ? "chevron.right" : "chevron.down")
                                        .font(Typeface.caption)
                                        .foregroundStyle(theme.textSecondary.color)
                                        .fixedIcon()
                                        .frame(width: Space.s6, height: Space.s6)
                                        .touchTarget()
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(folded.contains(heading.from) ? "Show section" : "Fold section")
                            }
                            .padding(.leading, CGFloat(heading.level - 1) * Space.s4)
                            .padding(.vertical, Space.s1)
                        }
                    }
                    .padding(Space.s4)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Backdrop().ignoresSafeArea())
        .sheetHeader("Outline", close: "Done", onClose: onClose)
        .onChange(of: headings) { folded.formIntersection(headings.map(\.from)) }
    }
}

/// Words in the doc, the section and the selection, and how far along the targets are.
struct WritingCountsLine: View {
    let stats: WritingStats
    let docTarget: Int?
    let goals: WritingGoals
    var editedAt: Date? = nil

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.s3) {
                metadata
                Spacer(minLength: 0)
                dailyProgress
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: Space.s1) {
                metadata
                dailyProgress
            }
        }
        .font(Typeface.caption)
        .foregroundStyle(Theme.current.textSecondary.color)
        .monospacedDigit()
        .padding(.horizontal, Space.s4)
    }

    private var metadata: some View {
        let counts = Self.summary(stats, docTarget: docTarget)
        let edited = editedAt.map { "Edited \($0.ago())" }
        return Text(edited.map { "\($0) · \(counts)" } ?? counts)
    }

    @ViewBuilder private var dailyProgress: some View {
        if goals.dailyTarget > 0 {
            HStack(spacing: Space.s2) {
                Text("Today \(goals.written.formatted()) of \(goals.dailyTarget.formatted())")
                ProgressView(value: WritingGoals.progress(goals.written, of: goals.dailyTarget) ?? 0)
                    .frame(width: Space.s7)
                    .tint(Theme.current.accent.color)
                    .accessibilityLabel("Today's goal")
            }
        }
    }

    nonisolated static func summary(_ stats: WritingStats, docTarget: Int?) -> String {
        var parts = [docTarget.map { "\(stats.words.formatted()) of \($0.formatted()) words" } ?? words(stats.words)]
        if stats.section > 0, stats.section != stats.words { parts.append("section \(stats.section.formatted())") }
        if stats.selection > 0 { parts.append("\(stats.selection.formatted()) selected") }
        return parts.joined(separator: " · ")
    }

    nonisolated private static func words(_ count: Int) -> String {
        count == 1 ? "1 word" : "\(count.formatted()) words"
    }
}

/// How the page looks and behaves, and the doc's and the day's word targets.
struct WritingSettingsSheet: View {
    @Binding var settings: WritingSettings
    @Binding var dailyTarget: Int
    var style: Binding<WritingStyle>? = nil
    let docTarget: Int?
    let onDocTarget: (Int?) -> Void

    @State private var docTargetText = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.s3) {
                        VStack(alignment: .leading, spacing: Space.s2) {
                            GlassGroup {
                                VStack(alignment: .leading, spacing: Space.s3) {
                                    Toggle("Focus mode", isOn: $settings.focus)
                                    Toggle("Typewriter scrolling", isOn: $settings.typewriter)
                                    Toggle("Markdown source", isOn: $settings.sourceMode)
                                    Toggle("Smart quotes and dashes", isOn: $settings.smartPunctuation)
                                    PickerRow("Font", selection: $settings.serif) {
                                        Text("Sans serif").tag(false)
                                        Text("Serif").tag(true)
                                    }
                                }
                                .padding(.vertical, Space.s2)
                            }
                        }
                        if let style {
                            VStack(alignment: .leading, spacing: Space.s2) {
                                GlassGroup {
                                    VStack(alignment: .leading, spacing: Space.s3) {
                                        PickerRow("Citation style", selection: style) {
                                            ForEach(WritingStyle.allCases) { Text($0.name).tag($0) }
                                        }
                                    }
                                    .padding(.vertical, Space.s2)
                                }
                            }
                        }
                        VStack(alignment: .leading, spacing: Space.s2) {
                            SectionLabel("Targets")
                            GlassGroup {
                                VStack(alignment: .leading, spacing: Space.s3) {
                                    TextField("Words for this doc", text: $docTargetText, prompt: .prompt("Words for this doc"))
                                        #if os(iOS)
                                        .keyboardType(.numberPad)
                                        #endif
                                        .raisedField()
                                        .onSubmit(saveDocTarget)
                                    Stepper("Each day: \(dailyTarget == 0 ? "no goal" : "\(dailyTarget.formatted()) words")", value: $dailyTarget, in: 0...20_000, step: 250)
                                }
                                .padding(.vertical, Space.s2)
                            }
                        }
                        VStack(alignment: .leading, spacing: Space.s2) {
                            SectionLabel("Acknowledgements")
                            GlassGroup {
                                VStack(alignment: .leading, spacing: Space.s3) {
                                    ForEach(WritingCredits.all, id: \.name) { credit in
                                        VStack(alignment: .leading, spacing: Space.s1) {
                                            Text(credit.name).font(Typeface.body)
                                            Text(credit.detail).font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
                                        }
                                    }
                                }
                                .padding(.vertical, Space.s2)
                            }
                        }
                    }
                    .font(Typeface.body)
                    .foregroundStyle(Theme.current.textPrimary.color)
                    .pickerStyle(.menu)
                    .padding(Space.s4)
                }
            }
            .sheetHeader("Writing", onClose: { dismiss() })
            .tint(Theme.current.accent.color)
            .onAppear { docTargetText = docTarget.map(String.init) ?? "" }
            .onDisappear(perform: saveDocTarget)
        }
    }

    private func saveDocTarget() {
        let digits = docTargetText.filter(\.isNumber)
        let target = Int(digits).flatMap { $0 > 0 ? $0 : nil }
        if target != docTarget { onDocTarget(target) }
    }
}

/// What the writing page is built on, credited as each licence asks.
enum WritingCredits {
    struct Credit {
        let name: String
        let detail: String
    }

    static let all = [
        Credit(name: "citeproc-js", detail: "By Frank Bennett. Formats citations and bibliographies. Used unmodified under the Common Public Attribution License 1.0."),
        Credit(name: "Citation Style Language", detail: "The APA, MLA and Chicago author-date styles and the US English locale, by the CSL project and each style's authors, under CC BY-SA 3.0."),
        Credit(name: "CodeMirror", detail: "By Marijn Haverbeke and others. The editor itself, under the MIT License."),
    ]
}

// MARK: - Slash commands

/// Blocks and links reachable from `/` in the editor or from the compact command sheet.
enum WritingSlashCommand: String, CaseIterable, Identifiable, Sendable {
    case h1
    case h2
    case h3
    case bullet
    case numbered
    case task
    case quote
    case callout
    case wikilink
    case photo
    case codeBlock
    case divider

    var id: String { rawValue }

    var jsID: String { rawValue }

    var title: String {
        switch self {
        case .h1: "Heading 1"
        case .h2: "Heading 2"
        case .h3: "Heading 3"
        case .bullet: "Bullet list"
        case .numbered: "Numbered list"
        case .task: "Task checkbox"
        case .quote: "Blockquote"
        case .callout: "Callout"
        case .wikilink: "Wikilink"
        case .photo: "Photo"
        case .codeBlock: "Code block"
        case .divider: "Divider"
        }
    }

    var subtitle: String {
        switch self {
        case .h1: "Large heading (#)"
        case .h2: "Section heading (##)"
        case .h3: "Subsection heading (###)"
        case .bullet: "Bulleted item (- )"
        case .numbered: "Numbered item (1. )"
        case .task: "To-do checkbox (- [ ])"
        case .quote: "Quoted passage (> )"
        case .callout: "Note callout (> [!NOTE])"
        case .wikilink: "Link to another doc [[Title]]"
        case .photo: "Choose from Totality Photos"
        case .codeBlock: "Fenced code block (```)"
        case .divider: "Horizontal rule (---)"
        }
    }

    var slashToken: String {
        switch self {
        case .h1: "/h1"
        case .h2: "/h2"
        case .h3: "/h3"
        case .bullet: "/bullet"
        case .numbered: "/numbered"
        case .task: "/task"
        case .quote: "/quote"
        case .callout: "/callout"
        case .wikilink: "/wikilink"
        case .photo: "/photo"
        case .codeBlock: "/code"
        case .divider: "/divider"
        }
    }

    var systemImage: String {
        switch self {
        case .h1, .h2, .h3: "textformat.size"
        case .bullet: "list.bullet"
        case .numbered: "list.number"
        case .task: "checklist"
        case .quote: "text.quote"
        case .callout: "info.circle"
        case .wikilink: "link.badge.plus"
        case .photo: "photo"
        case .codeBlock: "chevron.left.forwardslash.chevron.right"
        case .divider: "minus"
        }
    }

    private var searchKeywords: [String] {
        switch self {
        case .h1: ["h1", "heading 1", "title", "large"]
        case .h2: ["h2", "heading 2", "subheading", "section"]
        case .h3: ["h3", "heading 3", "subsection"]
        case .bullet: ["bullet", "list", "unordered", "ul"]
        case .numbered: ["numbered", "ordered", "list", "ol", "1."]
        case .task: ["task", "todo", "checkbox", "checklist", "check"]
        case .quote: ["quote", "blockquote"]
        case .callout: ["callout", "note", "admonition", "tip"]
        case .wikilink: ["wikilink", "link", "doc", "page", "[["]
        case .photo: ["photo", "photos", "image", "picture"]
        case .codeBlock: ["code", "codeblock", "fence", "pre"]
        case .divider: ["divider", "hr", "rule", "line", "---"]
        }
    }

    static func matching(_ rawQuery: String, in commands: [WritingSlashCommand] = allCases) -> [WritingSlashCommand] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let query = trimmed.hasPrefix("/") ? String(trimmed.dropFirst()) : trimmed
        guard !query.isEmpty else { return commands }
        return commands.filter { command in
            command.title.lowercased().contains(query)
                || command.slashToken.dropFirst().contains(query)
                || command.searchKeywords.contains { $0.contains(query) }
        }
    }
}

/// Compact inline `/` slash-command picker shown above the bottom bar while typing `/` in the doc.
struct WritingSlashBar: View {
    let query: String
    var commands = WritingSlashCommand.allCases
    let onSelect: (WritingSlashCommand) -> Void
    let onDismiss: () -> Void

    var body: some View {
        let theme = Theme.current
        let matches = WritingSlashCommand.matching(query, in: commands)
        VStack(alignment: .leading, spacing: Space.s2) {
            HStack(spacing: Space.s2) {
                Text(query.isEmpty ? "Insert block" : "Matching /\(query)")
                    .font(Typeface.caption.weight(.semibold))
                    .foregroundStyle(theme.textSecondary.color)
                Spacer(minLength: 0)
                Button(action: onDismiss) {
                    Text("Close")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .touchTarget()
                }
                    .buttonStyle(.plain)
            }
            if matches.isEmpty {
                Text("No matching commands")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textTertiary.color)
                    .padding(.vertical, Space.s1)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Space.s2) {
                        ForEach(matches) { command in
                            Button {
                                onSelect(command)
                            } label: {
                                HStack(spacing: Space.s1) {
                                    Image(systemName: command.systemImage)
                                        .font(Typeface.caption.weight(.semibold))
                                        .foregroundStyle(theme.accent.color)
                                    Text(command.title)
                                        .font(Typeface.callout)
                                        .foregroundStyle(theme.textPrimary.color)
                                }
                                .padding(.horizontal, Space.s3)
                                .padding(.vertical, Space.s2)
                                .neumorphic(.subtle, in: Capsule())
                                .touchTarget(gap: Space.s2)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(command.title)
                        }
                    }
                    .padding(.vertical, Space.s1)
                }
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s2)
        .background(theme.surface.color, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        .padding(.horizontal, Space.s3)
    }
}

/// Compact command sheet so all block types, callouts, and links are reachable without horizontal scrolling.
struct WritingCommandSheet: View {
    var commands = WritingSlashCommand.allCases
    let onSelect: (WritingSlashCommand) -> Void

    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    private var matches: [WritingSlashCommand] {
        WritingSlashCommand.matching(query, in: commands)
    }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            VStack(spacing: 0) {
                SearchBox("Filter commands", text: $query)
                    .padding([.horizontal, .top], Space.s4)
                if matches.isEmpty {
                    ReaderMessage(systemImage: "magnifyingglass", title: "No matching commands")
                } else {
                    List(matches) { command in
                        Button {
                            dismiss()
                            onSelect(command)
                        } label: {
                            HStack(spacing: Space.s3) {
                                Image(systemName: command.systemImage)
                                    .font(Typeface.callout.weight(.semibold))
                                    .foregroundStyle(theme.accent.color)
                                    .fixedIcon()
                                    .frame(width: Space.s6, height: Space.s6)
                                    .background(theme.highlight.color, in: RoundedRectangle(cornerRadius: Radius.sm))
                                VStack(alignment: .leading, spacing: Space.s1) {
                                    Text(command.title)
                                        .font(Typeface.callout.weight(.medium))
                                        .foregroundStyle(theme.textPrimary.color)
                                    Text(command.subtitle)
                                        .font(Typeface.caption)
                                        .foregroundStyle(theme.textSecondary.color)
                                }
                                Spacer(minLength: 0)
                                Text(command.slashToken)
                                    .font(Typeface.micro)
                                    .foregroundStyle(theme.textSecondary.color)
                                    .padding(.horizontal, Space.s2)
                                    .padding(.vertical, Space.s1)
                                    .background(theme.textPrimary.color.opacity(Glass.chip), in: Capsule())
                            }
                        }
                        .glassGroupRow(GlassGroupPosition(command, in: matches))
                    }
                    .contentMargins(.top, Space.s4, for: .scrollContent)
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .background(Backdrop())
            .sheetHeader("Insert", close: "Cancel", onClose: { dismiss() })
        }
        .halfSheet()
    }
}

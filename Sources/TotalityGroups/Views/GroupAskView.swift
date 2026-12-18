import SwiftUI
import TotalityCore
import TotalityUI

/// Ask Totality inside a group (mockup screens 17–23): pick sources, ask, and read an answer in which every
/// line cites the passage it came from. Sources are opened on this phone for each answer and never kept.
struct GroupAskView: View {
    let model: GroupsModel
    let group: Group
    let onClose: () -> Void

    enum Phase: Equatable {
        case idle
        case starting
        case reading(String)
        case answered(CitedAnswer, [AskSource])
        case failed(title: String, detail: String)
    }

    @State private var options: [AskSourceOption] = []
    @State private var picked: [AskSourceOption] = []
    @State private var picking = false
    @State private var question = ""
    @State private var asked: String?
    @State private var phase = Phase.idle
    @State private var runToken: UUID?
    @State private var task: Task<Void, Never>?
    @State private var citation: Citation?

    struct Citation: Identifiable {
        let index: Int
        let sources: [AskSource]
        let answer: CitedAnswer
        var id: Int { index }
    }

    var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s3) {
            ModuleHeader("Ask Totality", backTitle: "Done", onBack: { task?.cancel(); onClose() }) {
                if !picked.isEmpty {
                    HeaderPill("\(picked.count) source\(picked.count == 1 ? "" : "s")") { picking = true }
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if picked.isEmpty { firstRun } else { conversation }
                }
            }
            .scrollClipDisabled()
            if !picked.isEmpty { askBar }
        }
        .padding(Space.s4)
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .background(Backdrop().ignoresSafeArea())
        .task { options = await model.askSourceOptions(in: group) }
        .sheet(isPresented: $picking) {
            AskSourcePicker(options: options, picked: picked) { chosen in
                picked = chosen
                picking = false
            } onCancel: { picking = false }
        }
        .sheet(item: $citation) { citation in
            AskCitationView(citation: citation, group: group) { self.citation = nil }
        }
    }

    private var firstRun: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s3) {
            Text("Choose your first source").font(Typeface.title)
            Text("Ask can’t read any of your content yet.").font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
            HeaderPill("Choose sources", systemImage: "plus", isProminent: true, expands: true) { picking = true }
            Text("Only documents you can open are available. Your question stays on this phone.")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
        }
        .itemCard()
    }

    @ViewBuilder private var conversation: some View {
        let theme = Theme.current
        Text(picked.map(\.title).joined(separator: " · "))
            .font(Typeface.caption)
            .foregroundStyle(theme.textSecondary.color)
        if let asked {
            VStack(alignment: .leading, spacing: Space.s1) {
                Text("You").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                Text(asked).font(Typeface.headline)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .itemCard()
        }
        switch phase {
        case .idle:
            EmptyView()
        case .starting:
            progress("Starting Ask", detail: nil)
        case .reading(let detail):
            progress("Checking the documents", detail: detail)
        case .answered(let answer, let sources):
            answerCard(answer, sources: sources)
        case .failed(let title, let detail):
            VStack(alignment: .leading, spacing: Space.s3) {
                Text(title).font(Typeface.headline)
                Text(detail).font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
                HeaderPill("Try again", isProminent: true, expands: true) { if let asked { run(asked) } }
            }
            .itemCard()
        }
    }

    private func progress(_ title: String, detail: String?) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: Space.s2) {
                ProgressView()
                Text(title).font(Typeface.headline)
            }
            if let detail { Text(detail).font(Typeface.caption).foregroundStyle(theme.textSecondary.color) }
            HeaderPill("Cancel", expands: true) { task?.cancel() }
        }
        .itemCard()
    }

    private func answerCard(_ answer: CitedAnswer, sources: [AskSource]) -> some View {
        let theme = Theme.current
        let cited = answer.citedSources
        return VStack(alignment: .leading, spacing: Space.s3) {
            ForEach(answer.lines) { line in
                let number = (cited.firstIndex(of: line.passage.source) ?? 0) + 1
                Button {
                    citation = Citation(index: line.id, sources: sources, answer: answer)
                } label: {
                    VStack(alignment: .leading, spacing: Space.s1) {
                        Text(line.text).font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                            .multilineTextAlignment(.leading)
                        Text("\(number) · \(sources[line.passage.source].title)")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(SoftPress())
                .accessibilityHint("Opens the passage this comes from")
            }
        }
        .itemCard()
    }

    private var askBar: some View {
        let theme = Theme.current
        let busy = phase == .starting || { if case .reading = phase { return true } else { return false } }()
        return HStack(spacing: Space.s2) {
            TextField("", text: $question, prompt: Text(asked == nil ? "Ask about these sources" : "Ask a follow-up")
                .foregroundStyle(theme.textTertiary.color), axis: .vertical)
                .font(Typeface.body)
                .lineLimit(1...4)
                .raisedField()
            HeaderPill("Ask", isProminent: true) {
                let words = question.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !words.isEmpty else { return }
                question = ""
                run(words)
            }
            .disabled(busy || question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func run(_ words: String) {
        task?.cancel()
        asked = words
        guard let answering = model.sourceAnswering else {
            phase = .failed(title: "Ask couldn’t start", detail: "Ask Totality isn’t set up on this phone.")
            return
        }
        phase = .starting
        let chosen = picked
        let token = UUID()
        runToken = token
        task = Task { @MainActor in
            // A newer question owns the screen; an older run that ends late changes nothing.
            func settle(_ next: Phase, restore: Bool = false) {
                guard runToken == token else { return }
                phase = next
                if restore { question = words }
            }
            do {
                // Access is checked again here, so a doc someone lost access to since picking isn't read.
                let sources = try await model.openAskSources(chosen, in: group)
                let answer = try await answering.answer(words, from: sources) { step in
                    guard runToken == token else { return }
                    switch step {
                    case .starting: phase = .starting
                    case .reading(let index, let count, let title): phase = .reading("Reading \(title) · \(index) of \(count)")
                    }
                }
                guard !Task.isCancelled else { return settle(.idle, restore: true) }
                settle(.answered(answer, sources))
            } catch is CancellationError {
                settle(.idle, restore: true)
            } catch SourceAnsweringError.unavailable(let detail) {
                settle(.failed(title: "Ask couldn’t start", detail: detail))
            } catch SourceAnsweringError.nothingFound {
                settle(.failed(title: "Not in these sources", detail: "Choose other sources or ask another way."))
            } catch {
                guard !Task.isCancelled else { return settle(.idle, restore: true) }
                settle(.failed(title: "Ask couldn’t answer", detail: GroupsModel.describe(error)))
            }
        }
    }
}

/// Pick what Ask may read for this question (mockup screen 18).
struct AskSourcePicker: View {
    let options: [AskSourceOption]
    let onDone: ([AskSourceOption]) -> Void
    let onCancel: () -> Void
    @State private var chosen: Set<String>
    @State private var filter = ""

    init(options: [AskSourceOption], picked: [AskSourceOption], onDone: @escaping ([AskSourceOption]) -> Void,
         onCancel: @escaping () -> Void) {
        self.options = options
        self.onDone = onDone
        self.onCancel = onCancel
        _chosen = State(initialValue: Set(picked.map(\.id)))
    }

    private var shown: [AskSourceOption] {
        let words = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty ? options : options.filter { $0.title.localizedCaseInsensitiveContains(words) }
    }

    var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s3) {
            ModuleHeader("Choose sources", backTitle: "Cancel", onBack: onCancel) { EmptyView() }
            TextField("", text: $filter, prompt: Text("Find a document").foregroundStyle(theme.textTertiary.color))
                .font(Typeface.body)
                .raisedField()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s2) {
                    if options.isEmpty {
                        Text("Nothing here you can open yet").font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
                            .itemCard()
                    }
                    ForEach(shown) { option in
                        Toggle(isOn: Binding(get: { chosen.contains(option.id) }, set: { on in
                            if on { chosen.insert(option.id) } else { chosen.remove(option.id) }
                        })) {
                            VStack(alignment: .leading, spacing: Space.s1) {
                                Text(option.title).font(Typeface.callout)
                                Text(option.detail).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                            }
                        }
                        .itemCard()
                    }
                }
            }
            .scrollClipDisabled()
            Text("Read only. Ask checks your access before each answer.")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
            HeaderPill("Use \(chosen.count) source\(chosen.count == 1 ? "" : "s")", isProminent: true, expands: true) {
                onDone(options.filter { chosen.contains($0.id) })
            }
            .disabled(chosen.isEmpty)
        }
        .padding(Space.s4)
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .background(Backdrop().ignoresSafeArea())
    }
}

/// The passage behind one line (mockup screen 20).
struct AskCitationView: View {
    let citation: GroupAskView.Citation
    let group: Group
    let onClose: () -> Void
    @State private var index: Int

    init(citation: GroupAskView.Citation, group: Group, onClose: @escaping () -> Void) {
        self.citation = citation
        self.group = group
        self.onClose = onClose
        _index = State(initialValue: citation.index)
    }

    var body: some View {
        let theme = Theme.current
        let lines = citation.answer.lines
        let line = lines[min(max(index, 0), lines.count - 1)]
        let cited = citation.answer.citedSources
        let source = citation.sources[line.passage.source]
        let number = (cited.firstIndex(of: line.passage.source) ?? 0) + 1
        VStack(spacing: Space.s3) {
            ModuleHeader(source.title, backTitle: "Back to answer", onBack: onClose) { EmptyView() }
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    Text("\(source.detail) · Source \(number) of \(cited.count)")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                    if let heading = line.passage.heading {
                        Text("\(heading) · Paragraph \(line.passage.paragraph + 1)").font(Typeface.headline)
                    } else {
                        Text("Paragraph \(line.passage.paragraph + 1)").font(Typeface.headline)
                    }
                    Text(line.passage.text).font(Typeface.body).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .itemCard()
                }
            }
            .scrollClipDisabled()
            if index + 1 < lines.count {
                HeaderPill("Next citation", expands: true) { index += 1 }
            }
        }
        .padding(Space.s4)
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .background(Backdrop().ignoresSafeArea())
    }
}

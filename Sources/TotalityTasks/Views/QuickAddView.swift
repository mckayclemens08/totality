import SwiftUI
import TotalityUI

/// Type a task the way you'd say it. What's understood shows underneath as you type, each piece removable. All of it is read on this device.
public struct QuickAddView: View {
    let model: TasksModel
    let bucket: TaskBucket
    /// A project or area to add into, and a heading in it.
    var list: UUID?
    var heading: UUID?
    private let addShared: ((String) async -> Bool)?
    let onDone: () -> Void
    @State private var text = ""
    @State private var added = 0
    @State private var confirmingDiscard = false
    @State private var isAddingShared = false
    /// Pieces taken back with their ×: they stay in the title.
    @State private var ignored: [String] = []
    @State private var pickedDay: TaskDay?
    @State private var pickedList: UUID?
    @State private var pickingList = false
    /// Inbox picked over the list the sheet was opened in.
    @State private var inbox = false
    @FocusState private var isFocused: Bool

    public init(model: TasksModel, bucket: TaskBucket, list: UUID? = nil, heading: UUID? = nil, onDone: @escaping () -> Void) {
        self.model = model
        self.bucket = bucket
        self.list = list
        self.heading = heading
        self.addShared = nil
        self.onDone = onDone
    }

    init(model: TasksModel, addShared: @escaping (String) async -> Bool, onDone: @escaping () -> Void) {
        self.model = model
        self.bucket = .anytime
        self.addShared = addShared
        self.onDone = onDone
    }

    private var hasText: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var parsed: [ParsedTask] {
        QuickAddParser.parseLines(
            text, now: model.now, calendar: model.calendar, lists: model.namedLists.map(\.name), ignoring: ignored
        )
    }

    public var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    VStack(alignment: .leading, spacing: Space.s3) {
                    TextField(
                        "Title", text: $text,
                        prompt: .prompt(addShared == nil ? "New task, like “call home tomorrow 6pm”" : "Title"), axis: addShared == nil ? .vertical : .horizontal
                    )
                        .font(Typeface.body)
                        .foregroundStyle(theme.textPrimary.color)
                        .focused($isFocused)
                        .disabled(isAddingShared)
                        .lineLimit(1...8)
                        .onSubmit {
                            if addShared != nil { Task { await add(keepOpen: false) } }
                        }
                        .onChange(of: text) { old, new in
                            if addShared == nil { model.quickAddDraft = new }
                            // Return at the end adds the task and starts the next. A pasted list stays to be checked.
                            if addShared == nil, new.hasSuffix("\n"), new.count == old.count + 1 {
                                text = String(new.dropLast())
                                Task { await add(keepOpen: true) }
                            }
                        }
                        if addShared == nil {
                            QuickAddPreview(parsed: parsed, text: text, model: model) { ignored.append($0) }
                        }
                    }
                    .padding(Space.s4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
                    if addShared == nil { choices }
                    if added > 0 {
                        Text(added == 1 ? "1 task added" : "\(added) tasks added")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    HeaderPill(addShared == nil && parsed.count > 1 ? "Add \(parsed.count)" : "Add", isProminent: true, expands: true) {
                        Task { await add(keepOpen: false) }
                    }
                    .disabled(addShared == nil ? parsed.isEmpty : !hasText || isAddingShared)
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("New task", close: added > 0 && !hasText ? "Done" : "Cancel", isCloseDisabled: isAddingShared, onClose: {
                if hasText { confirmingDiscard = true } else { onDone() }
            })
            .sheet(isPresented: $pickingList) {
                MoveSheet(model: model, ids: [], title: "Add to", onPick: { destination in
                    if case .list(let id, _) = destination { pickedList = id } else { pickedList = nil; inbox = true }
                }) { pickingList = false }
            }
            .confirmationDialog("Discard this draft?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
                Button("Discard draft", role: .destructive) {
                    if addShared == nil { model.quickAddDraft = "" }
                    onDone()
                }
                Button("Cancel", role: .cancel) {}
            }
        }
        .interactiveDismissDisabled(hasText || isAddingShared)
        .tint(theme.accent.color)
        .onAppear {
            isFocused = true
            if addShared == nil, text.isEmpty { text = model.quickAddDraft }
            #if DEBUG
            if model.samplePage == "quickadd" { text = "Water plants Mondays 8am #home" }
            #endif
        }
    }

    private var listID: UUID? { pickedList ?? (inbox ? nil : list) }

    private var choices: some View {
        let today = model.today
        let tomorrow = today.adding(days: 1, in: model.calendar)
        return FlowRow {
            FilterPill("Today", isSelected: pickedDay == today) { pickedDay = pickedDay == today ? nil : today }
            FilterPill("Tomorrow", isSelected: pickedDay == tomorrow) { pickedDay = pickedDay == tomorrow ? nil : tomorrow }
            FilterPill(model.list(listID)?.displayName ?? "Inbox", systemImage: "list.bullet", isSelected: false) { pickingList = true }
        }
    }

    private func add(keepOpen: Bool) async {
        if let addShared {
            guard hasText, !isAddingShared else { return }
            isAddingShared = true
            defer { isAddingShared = false }
            if await addShared(text) { onDone() }
            return
        }
        guard !parsed.isEmpty else { return }
        let submitted = text
        let made = await model.submitQuickAdd(
            submitted, in: inbox && pickedList == nil ? .inbox : bucket, list: listID,
            heading: listID == list ? heading : nil, day: pickedDay, ignoring: ignored
        )
        added += made.count
        if text == submitted {
            text = ""
            ignored = []
        }
        if !keepOpen, !made.isEmpty, !hasText { onDone() }
    }
}

/// What each understood piece means, or the list of tasks when there are several lines.
struct QuickAddPreview: View {
    let parsed: [ParsedTask]
    let text: String
    let model: TasksModel

    var onRemove: (String) -> Void = { _ in }

    var body: some View {
        let theme = Theme.current
        if parsed.count == 1, let task = parsed.first, !task.pieces.isEmpty {
            FlowRow {
                ForEach(Array(task.pieces.enumerated()), id: \.offset) { _, piece in
                    let meaning = piece.part == .tag
                        ? Meaning(text: String(line[piece.range].dropFirst()), systemImage: "number")
                        : meaning(of: piece.part, in: task)
                    Button {
                        onRemove(ParsedTask.phrase(piece, in: line))
                    } label: {
                        HStack(spacing: Space.s2) {
                            Label(meaning.text, systemImage: meaning.systemImage)
                            Image(systemName: "xmark").font(Typeface.micro).accessibilityHidden(true)
                        }
                        .font(Typeface.caption)
                        .foregroundStyle(meaning.isWarning ? theme.danger.color : theme.textPrimary.color)
                        .padding(.horizontal, Space.s3)
                        .padding(.vertical, Space.s2)
                        .neumorphic(.subtle, in: Capsule())
                        .touchTarget()
                    }
                    .buttonStyle(TextPress())
                    .accessibilityLabel("Remove \(meaning.text)")
                }
            }
        } else if parsed.count > 1 {
            VStack(alignment: .leading, spacing: Space.s2) {
                Text("\(parsed.count) tasks, one per line")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                ForEach(Array(parsed.prefix(12).enumerated()), id: \.offset) { _, task in
                    HStack(spacing: Space.s2) {
                        TickMark(isDone: false, diameter: Space.s4)
                        Text(task.title.isEmpty ? "New task" : task.title)
                            .font(Typeface.callout.weight(.regular))
                            .foregroundStyle(theme.textPrimary.color)
                            .lineLimit(1)
                        if let first = task.pieces.first.map({ meaning(of: $0.part, in: task) }) {
                            Text(first.text).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                        }
                    }
                }
            }
        }
    }

    struct Meaning {
        let text: String
        let systemImage: String
        var isWarning = false
    }

    /// The line the pieces were read from, without a bullet or a number in front.
    private var line: String {
        (text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text)
            .trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: #"^([-*•]\s*(\[[ xX]\]\s*)?|\d+[.)]\s*)"#, with: "", options: .regularExpression)
    }

    func meaning(of part: ParsedTask.Part, in task: ParsedTask) -> Meaning {
        let today = model.today
        let calendar = model.calendar
        switch part {
        case .when:
            let day = task.when.map { TaskText.day($0, today: today, in: calendar) } ?? ""
            return .init(text: day + (task.isEvening ? " evening" : ""), systemImage: "calendar")
        case .time: return .init(text: task.time.map { TaskText.time($0, in: calendar) } ?? "", systemImage: "clock")
        case .deadline:
            guard let deadline = task.deadline else { return .init(text: "", systemImage: "flag") }
            return .init(text: TaskText.deadline(deadline, today: today, in: calendar), systemImage: "flag",
                         isWarning: today.days(to: deadline, in: calendar) <= TaskRules.deadlineNear)
        case .place: return .init(text: task.place == .someday ? "Someday" : "Anytime", systemImage: "archivebox")
        case .priority: return .init(text: task.priority.name + " priority", systemImage: "exclamationmark")
        case .tag: return .init(text: task.tags.joined(separator: ", "), systemImage: "number")
        case .repeats:
            let rule = task.repeats?.rule(start: task.when ?? today)
            return .init(text: rule?.shortSummary(in: calendar) ?? "", systemImage: "repeat")
        case .list: return .init(text: task.listName ?? "", systemImage: "list.bullet")
        }
    }
}

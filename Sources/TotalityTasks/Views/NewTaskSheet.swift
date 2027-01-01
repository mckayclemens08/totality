import SwiftUI
import TotalityUI

/// A task with its details, made from Search: title, list, an optional due time and a note.
public struct NewTaskSheet: View {
    let model: TasksModel
    let onDone: (TaskItem?) -> Void
    @State private var title: String
    @State private var list: UUID?
    @State private var hasDue = false
    @State private var due: Date
    @State private var notes = ""
    @State private var saving = false
    @State private var problem: String?
    @FocusState private var focused: Bool
    private let firstTitle: String

    public init(model: TasksModel, title: String, list: UUID? = nil, onDone: @escaping (TaskItem?) -> Void) {
        self.model = model
        self.onDone = onDone
        firstTitle = String(title.prefix(500))
        _title = State(initialValue: String(title.prefix(500)))
        _list = State(initialValue: list.flatMap { id in model.activeProjects.contains { $0.id == id } ? id : nil })
        let calendar = Calendar.current
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Date())) ?? Date()
        _due = State(initialValue: calendar.date(bySettingHour: 18, minute: 0, second: 0, of: tomorrow) ?? tomorrow)
    }

    private var canCreate: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !saving
    }

    public var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s3) {
            ModuleHeader("New task", backTitle: "Cancel", onBack: { if !saving { onDone(nil) } }) { EmptyView() }
            .padding(.bottom, Space.s1)
            PageScroll {
                VStack(alignment: .leading, spacing: Space.s4) {
                    VStack(alignment: .leading, spacing: Space.s2) {
                        Text("Title").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                        TextField("Title", text: $title, prompt: .prompt("Title"), axis: .vertical)
                            .font(Typeface.body)
                            .focused($focused)
                            .raisedField()
                    }
                    VStack(alignment: .leading, spacing: Space.s3) {
                        PickerRow("List", selection: $list) {
                            Text("Inbox").tag(UUID?.none)
                            ForEach(model.activeProjects) { project in
                                Text(project.name).tag(Optional(project.id))
                            }
                        }
                        Toggle("Due", isOn: Binding(
                            get: { hasDue },
                            set: { value in withMotion(Motion.snappy) { hasDue = value } }
                        ))
                        if hasDue {
                            DateTimeField("Date", selection: $due, displayedComponents: [.date])
                            DateTimeField("Time", selection: $due, displayedComponents: [.hourAndMinute])
                        }
                    }
                    .font(Typeface.body)
                    .itemCard()
                    TextField("Add a note", text: $notes, prompt: .prompt("Add a note"), axis: .vertical)
                        .font(Typeface.body)
                        .lineLimit(1...6)
                        .raisedField()
                    if let problem { StateBanner(problem, systemImage: "exclamationmark.circle") }
                    HeaderPill(saving ? "Creating…" : "Create task", isProminent: true, expands: true) { create() }
                        .disabled(!canCreate)
                }
            }
            .topScrollFade()
        }
        .headerPageInsets()
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .background(Backdrop().ignoresSafeArea())
        .onAppear { focused = title.isEmpty }
        // A swipe can't drop what was typed; Cancel still leaves.
        .interactiveDismissDisabled(saving || !notes.isEmpty || title != firstTitle)
    }

    private func create() {
        guard canCreate else { return }
        saving = true
        problem = nil
        Task {
            let task = await model.addTask(title: title, notes: notes, list: list, due: hasDue ? due : nil)
            saving = false
            if let task {
                onDone(task)
            } else {
                problem = model.notice ?? "That task couldn't be saved on this device. Try again."
            }
        }
    }
}

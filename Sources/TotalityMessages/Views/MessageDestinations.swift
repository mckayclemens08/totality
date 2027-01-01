import SwiftUI
import TotalityCore
import TotalityUI

struct MessageOutbox: View {
    let outbox: Outbox
    let close: () -> Void
    @State private var cancelling: OutboxItem?
    @State private var busy = Set<String>()
    @State private var resolved = Set<String>()
    var fixture: [OutboxItem]? = nil

    var items: [OutboxItem] { (fixture ?? outbox.items).filter { !resolved.contains($0.id) } }

    var body: some View {
        VStack(spacing: Space.s4) {
            ModuleHeader("Waiting to send", backTitle: "Messages", onBack: close)
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    if items.isEmpty { EmptyCard("All caught up", systemImage: "checkmark.circle") }
                    section(.failed, "Didn’t send")
                    section(.needsReview, "Needs a look")
                    section(.waiting, "Waiting for the internet")
                }
            }
        }
        .headerPageInsets().background(Backdrop()).edgeSwipeBack(close)
        .navigationBarBackButtonHidden()
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .confirmationDialog("Cancel this message?", isPresented: Binding(get: { cancelling != nil }, set: { if !$0 { cancelling = nil } }),
                            titleVisibility: .visible, presenting: cancelling) { item in
            Button("Cancel message", role: .destructive) { run(item, retry: false) }
            Button("Keep waiting", role: .cancel) {}
        } message: { item in
            Text(item.keepsDraft ? "No one will see it. Its words go back to the chat’s draft." : "No one will see it.")
        }
    }

    @ViewBuilder private func section(_ state: OutboxItem.State, _ title: String) -> some View {
        let rows = items.filter { $0.state == state }
        if !rows.isEmpty {
            SectionLabel(title, sentenceCase: true)
            GlassGroup {
                ForEach(rows) { item in
                    if item.id != rows.first?.id { RowLine() }
                    VStack(spacing: Space.s3) {
                        Button {
                            if fixture == nil { close(); outbox.review(item) }
                        } label: { label(item) }.buttonStyle(SoftPress())
                        HStack(spacing: Space.s2) {
                            if item.canRetry && state == .failed {
                                HeaderPill("Try again", isProminent: true, expands: true) { run(item, retry: true) }
                            }
                            if item.canCancel {
                                HeaderPill("Cancel", expands: true) { cancelling = item }
                            }
                            if state == .needsReview {
                                if fixture != nil {
                                    HeaderPill("Keep mine", expands: true) { resolved.insert(item.id) }
                                    HeaderPill("Use Google’s", isProminent: true, expands: true) { resolved.insert(item.id) }
                                } else {
                                    HeaderPill("Review", expands: true) { close(); outbox.review(item) }
                                }
                            }
                        }
                    }.padding(.vertical, Space.s3).disabled(busy.contains(item.id))
                }
            }
        }
    }

    private func label(_ item: OutboxItem) -> some View {
        let theme = Theme.current
        let icon = item.module == .mail ? "envelope" : item.module == .calendar ? "calendar" : item.module == .social ? "heart" : "bubble.left"
        let tone = item.module == .mail ? theme.blue : item.module == .calendar ? theme.gold : theme.clay
        return HStack(spacing: Space.s3) {
            Image(systemName: icon).foregroundStyle(theme.accentOn.color)
                .frame(width: Metric.headerButton, height: Metric.headerButton)
                .background(tone.color, in: RoundedRectangle(cornerRadius: Radius.sm))
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(item.place.isEmpty ? item.title : "To " + item.place).font(Typeface.callout)
                let detail = item.place.isEmpty ? item.detail : item.title
                if !detail.isEmpty { Text(detail).font(Typeface.caption).foregroundStyle(theme.textSecondary.color) }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if item.state == .waiting { Image(systemName: "clock").foregroundStyle(theme.textSecondary.color) }
        }.contentShape(Rectangle())
    }

    func perform(_ item: OutboxItem, retry: Bool) async {
        guard fixture == nil, outbox.items.contains(item) else { return }
        if retry, item.canRetry, item.state == .failed { await outbox.retry(item) }
        if !retry, item.canCancel { await outbox.cancel(item) }
    }

    private func run(_ item: OutboxItem, retry: Bool) {
        if fixture != nil { resolved.insert(item.id); return }
        guard busy.insert(item.id).inserted else { return }
        Task {
            defer { busy.remove(item.id) }
            await perform(item, retry: retry)
        }
    }
}

#if DEBUG
extension MessagePicture {
    static let queued = [
        OutboxItem(id: "trail", module: .messages, title: "See you at the trailhead", detail: "", state: .failed,
                   canRetry: true, canCancel: true, place: "Sam Okafor", keepsDraft: true),
        OutboxItem(id: "dentist", module: .calendar, title: "Dentist changed on Google", detail: "Yours says 10:00, Google says 10:30", state: .needsReview),
        OutboxItem(id: "permit", module: .mail, title: "Thank you, we’ll check in at 7", detail: "", state: .waiting, place: "Uinta Ranger District"),
        OutboxItem(id: "likes", module: .social, title: "2 likes", detail: "", state: .waiting)
    ]
    static let packing = ["Stove and one canister", "Bear can", "Map and compass"]
}

struct MessageSampleDestination: View {
    let page: MessagePicture
    let close: () -> Void
    @State private var tasks = ChatListPage.sampleTasks
    @State private var events = ChatListPage.sampleEvents

    var body: some View {
        if page == .outbox {
            MessageOutbox(outbox: Outbox(), close: close, fixture: MessagePicture.queued)
        } else {
            ChatListPage(title: "Packing", detail: "Trail Crew · everyone can edit", rows: tasks,
                         activity: events, people: ["Sam Okafor", "Dana Whitfield", "You"], editable: true,
                         close: close, fullList: nil, toggle: { id in
                if let i = tasks.firstIndex(where: { $0.id == id }) { tasks[i].done.toggle() }
            }, comment: { _, text in
                events.insert(.init(name: "You", text: text, time: "Now"), at: 0)
                return true
            })
        }
    }
}

extension ChatListPage {
    static let sampleTasks = [
        Row(id: UUID(), title: MessagePicture.packing[0], name: "Sam Okafor", detail: "Sam · Saturday", done: false),
        Row(id: UUID(), title: MessagePicture.packing[1], name: "Dana Whitfield", detail: "Dana", done: false),
        Row(id: UUID(), title: MessagePicture.packing[2], name: "", detail: "You", done: true)
    ]
    static let sampleEvents = [
        Event(name: "Dana Whitfield", text: "Dana finished Book campsite", time: "6 PM"),
        Event(name: "Sam Okafor", text: "Sam: “I’ll take the stove”", time: "5 PM")
    ]
}
#endif

/// Messages presents the already-authorized list. The owning module still handles edits.
public struct ChatListPage: View {
    public struct Row: Identifiable, Sendable {
        public let id: UUID
        let title: String
        let name: String
        let detail: String
        var done: Bool
        let photo: Data?
        public init(id: UUID, title: String, name: String, detail: String, done: Bool, photo: Data? = nil) {
            self.id = id
            self.title = title
            self.name = name
            self.detail = detail
            self.done = done
            self.photo = photo
        }
    }

    public struct Event: Sendable {
        let name: String
        let text: String
        let time: String
        let photo: Data?
        public init(name: String, text: String, time: String, photo: Data? = nil) {
            self.name = name
            self.text = text
            self.time = time
            self.photo = photo
        }
    }

    let title: String
    let detail: String
    let rows: [Row]
    let activity: [Event]
    let people: [String]
    let editable: Bool
    let close: () -> Void
    let fullList: (() -> Void)?
    let toggle: @MainActor (UUID) async -> Void
    let comment: @MainActor (UUID, String) async -> Bool

    public init(title: String, detail: String, rows: [Row], activity: [Event], people: [String], editable: Bool,
                close: @escaping () -> Void, fullList: (() -> Void)?,
                toggle: @escaping @MainActor (UUID) async -> Void,
                comment: @escaping @MainActor (UUID, String) async -> Bool) {
        self.title = title
        self.detail = detail
        self.rows = rows
        self.activity = activity
        self.people = people
        self.editable = editable
        self.close = close
        self.fullList = fullList
        self.toggle = toggle
        self.comment = comment
    }

    @State private var draft = ""
    @State private var members = false
    @State private var choosing = false
    @State private var dictating = false
    @State private var selectedTask: UUID?
    @State private var sending = false
    @State private var failed = false
    @FocusState private var writing: Bool

    public var body: some View {
        VStack(spacing: Space.s4) {
            PageBar(onBack: close) {
                PageBarTitle(title, detail: detail)
            } trailing: {
                HeaderButton("People", systemImage: "person.2") { members = true }
                HeaderMenu("More", systemImage: "ellipsis") {
                    if let fullList { Button("Open in Tasks", action: fullList) }
                    Button("Show people") { members = true }
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    if rows.isEmpty { EmptyCard("No tasks yet", systemImage: "checklist") }
                    else {
                        GlassGroup {
                            ForEach(rows) { row in
                                if row.id != rows.first?.id { RowLine() }
                                taskRow(row)
                            }
                        }
                    }
                    if !activity.isEmpty {
                        SectionLabel("Activity", sentenceCase: true)
                        GlassGroup {
                            ForEach(activity.indices, id: \.self) { i in
                                if i > 0 { RowLine() }
                                event(activity[i])
                            }
                        }
                    }
                }
            }
            if failed { Banner(text: "Couldn’t send the comment. Try again.") }
            if !rows.isEmpty {
                if let selectedTask, let target = rows.first(where: { $0.id == selectedTask }) {
                    Text(target.title).font(Typeface.caption).lineLimit(1)
                }
                if dictating {
                    Text("Tap the microphone on your keyboard to dictate a comment.").font(Typeface.caption)
                }
                ChatComposer(draft: $draft, writing: $writing, busy: sending, promptText: "Comment",
                             onAdd: { choosing = true }, hasAttachments: false,
                             onSend: {
                                 if let selectedTask, rows.contains(where: { $0.id == selectedTask }) { send(to: selectedTask) }
                                 else { choosing = true }
                             }, onDraftChanged: { failed = false; dictating = false },
                             onVoice: { input in
                                 switch input {
                                 case .drag: break
                                 case .handsFree, .lift: dictating = true; writing = true
                                 }
                             })
                    .disabled(sending)
            }
        }
        .headerPageInsets().background(Backdrop()).edgeSwipeBack(close)
        .navigationBarBackButtonHidden()
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .sheet(isPresented: $members) {
            ScrollView {
                GlassGroup {
                    ForEach(people.indices, id: \.self) { i in SettingsRow(people[i], hasChevron: false) }
                }.padding(Space.s4)
            }.sheetHeader("People", onClose: { members = false })
        }
        .confirmationDialog("Comment on which task?", isPresented: $choosing, titleVisibility: .visible) {
            ForEach(rows) { row in
                Button(row.title) { selectedTask = row.id; writing = true }
            }
        }
    }

    private func send(to id: UUID) {
        guard !sending, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { writing = true; return }
        sending = true
        Task {
            failed = !(await post(draft, to: id))
            if !failed { draft = ""; selectedTask = nil }
            sending = false
        }
    }

    func post(_ text: String, to id: UUID) async -> Bool {
        guard rows.contains(where: { $0.id == id }), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return await comment(id, text)
    }

    func tick(_ id: UUID) async {
        guard editable, rows.contains(where: { $0.id == id }) else { return }
        await toggle(id)
    }

    private func taskRow(_ row: Row) -> some View {
        let theme = Theme.current
        let tone = row.done ? theme.teal : row.id == rows.first?.id ? theme.gold : theme.clay
        return Button { Task { await tick(row.id) } } label: {
            HStack(spacing: Space.s3) {
                Image(systemName: row.done ? "checkmark.circle.fill" : "circle")
                    .font(Typeface.title).foregroundStyle(tone.color)
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(row.title).font(Typeface.callout).strikethrough(row.done)
                    if !row.detail.isEmpty { Text(row.detail).font(Typeface.caption).foregroundStyle(theme.textSecondary.color) }
                }
                Spacer()
                if !row.name.isEmpty { PersonFace(photo: row.photo, name: row.name, diameter: Space.s6) }
            }.padding(.vertical, Space.s3).contentShape(Rectangle())
        }.buttonStyle(SoftPress()).disabled(!editable)
    }

    private func event(_ event: Event) -> some View {
        HStack(spacing: Space.s2) {
            PersonFace(photo: event.photo, name: event.name, diameter: Space.s6)
            Text(event.text).font(Typeface.tileRow)
            Spacer()
            Text(event.time).font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
        }.padding(.vertical, Space.s2)
    }
}

import SwiftUI
import TotalityCore
import TotalityUI

extension MessagesModel {
    var isPicture: Bool {
        #if DEBUG
        skipsAutomaticLoad
        #else
        false
        #endif
    }

    var recentRecipients: [ProfileSuggestion] {
        #if DEBUG
        if skipsAutomaticLoad {
            return ["dana_w", "priya_n", "sam_okafor", "leo_marsh", "ana_reyes"].map {
                ProfileSuggestion(handle: $0, displayName: people.shownName(of: $0))
            }
        }
        #endif
        var seen = Set<String>()
        return chats.compactMap { chat in
            guard !chat.isGroup, !chat.isCrowded, !chat.isRequest, let handle = chat.otherPerson.flatMap(MessagesPeople.handle(of:)),
                  seen.insert(handle).inserted else { return nil }
            return ProfileSuggestion(handle: handle, displayName: people.title(of: chat))
        }
    }

    func startSelection(_ names: [String]) async -> String? {
        guard let first = names.first, names.count < GroupMembers.limit else { return nil }
        #if DEBUG
        if isPicture {
            guard names.allSatisfy({ name in recentRecipients.contains { $0.handle == name } }) else { return nil }
            return names.count > 1 ? "sample-bookclub" : "sample-" + String(first.prefix { $0 != "_" })
        }
        #endif
        if names.count == 1 { return await startChat(with: first) }
        return await startGroup(with: names.joined(separator: ","))
    }
}

struct RecipientChoice: View {
    let name: String
    let photo: Data?
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.s3) {
                PersonFace(photo: photo, name: name, diameter: Metric.headerButton - Space.hairline * 2)
                Text(name).font(Typeface.callout)
                Spacer()
                TickMark(isDone: selected)
            }
            .frame(minHeight: Space.s7 + Space.s3)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct NewMessageView: View {
    static var groupGuidance: String { "With more than \(GroupMembers.limit) people, start a group instead." }

    let model: MessagesModel
    let onDone: (String?) -> Void
    @State private var query = ""
    @State private var picked: [ProfileSuggestion] = []
    @State private var matches: [ProfileSuggestion] = []
    @State private var working = false

    private var choices: [ProfileSuggestion] {
        let token = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let local = model.recentRecipients.filter {
            token.isEmpty || $0.handle.localizedCaseInsensitiveContains(token) ||
            $0.displayName?.localizedCaseInsensitiveContains(token) == true
        }
        var seen = Set<String>()
        return (picked + local + matches).filter { seen.insert($0.handle).inserted }
    }

    var body: some View {
        VStack(spacing: Space.s4) {
            SearchBox("Name or username", text: $query).onSubmit(start)
            ScrollView {
                VStack(spacing: Space.s4) {
                    let rows = choices
                    if !rows.isEmpty {
                        GlassGroup {
                            ForEach(rows) { person in
                                if person.id != rows.first?.id { RowLine() }
                                let selected = picked.contains { $0.id == person.id }
                                RecipientChoice(name: person.displayName ?? person.handle, photo: model.people.photo(of: person.handle), selected: selected) {
                                    if selected { picked.removeAll { $0.id == person.id } }
                                    else { picked.append(person) }
                                    query = ""
                                    reset()
                                }
                                .disabled(!selected && picked.count >= GroupMembers.limit - 1)
                                .accessibilityHint("@\(person.handle)")
                            }
                        }
                    }
                    if !query.isEmpty || picked.count == 1 {
                        Text("If you haven't talked before, they'll see a request to accept first.").font(Typeface.caption)
                    }
                    RequestOffer(model: model)
                    if let notice = model.notice { Text(notice).font(Typeface.caption).foregroundStyle(Theme.current.danger.color) }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            Text(Self.groupGuidance)
                .font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if working { ProgressView() }
            else { HeaderPill("Start chat", isProminent: true, expands: true, action: start) }
        }
        .padding(Space.s4)
        .sheetHeader("New message", onClose: { onDone(nil) })
        .presentationDetents([.fraction(0.76), .large])
        .presentationDragIndicator(.visible)
        .onAppear(perform: reset)
        .task(id: query) {
            reset()
            matches = []
            guard !query.isEmpty, !model.isPicture else { return }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let token = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let result = await model.people.suggestions(for: String(token.drop { $0 == "@" }))
            if !Task.isCancelled { matches = result }
        }
    }

    private func reset() {
        model.notice = nil
        model.needsRequest = nil
        model.sentRequestTo = nil
    }

    private func start() {
        guard !working else { return }
        var names = picked.map(\.handle)
        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty {
            guard let name = MessagesUsername.normalized(typed) else { model.notice = "Choose a person or enter a username."; return }
            if !names.contains(name) { names.append(name) }
        }
        guard names.count < GroupMembers.limit else { model.notice = "Choose up to 19 other people."; return }
        guard !names.isEmpty else { model.notice = "Choose someone first."; return }
        working = true
        Task {
            let chat = await model.startSelection(names)
            working = false
            if let chat { onDone(chat) }
        }
    }
}

struct DisappearingSheet: View {
    let chat: ChatModel
    let messages: MessagesModel
    @Environment(\.dismiss) private var dismiss
    @State private var pending: Disappearing?
    @State private var busy = false
    @State private var useDefault = false
    @State private var sampleSetting: Disappearing?

    private var current: Disappearing { sampleSetting ?? chat.disappearing }

    var body: some View {
        ScrollView {
            VStack(spacing: Space.s4) {
                GlassGroup {
                    ForEach(Disappearing.allCases) { setting in
                        if setting != .off { RowLine() }
                        ChoiceMarkRow(setting.choiceTitle, isOn: current == setting) {
                            guard current != setting else { return }
                            if setting == .off { apply(setting) } else { pending = setting }
                        }
                    }
                }
                GlassGroup {
                    SwitchRow("Use this for new chats", isOn: Binding(get: { useDefault }, set: { value in
                        useDefault = value
                        if !messages.isPicture { messages.setNewChatsDisappear(value ? current : .off) }
                    }))
                }
                if let notice = chat.notice { Text(notice).font(Typeface.caption).foregroundStyle(Theme.current.danger.color) }
            }.padding(Space.s4)
        }
        .disabled(busy)
        .sheetHeader("Disappearing messages", onClose: { dismiss() })
        .presentationDetents([.fraction(0.56), .large])
        .presentationDragIndicator(.visible)
        .onAppear {
            if messages.isPicture { sampleSetting = .week }
            useDefault = current != .off && current == messages.newChatsDisappear
        }
        .confirmationDialog("Turn on for everyone here?", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), titleVisibility: .visible, presenting: pending) { setting in
            Button(setting.label) { apply(setting) }
            Button("Cancel", role: .cancel) {}
        } message: { setting in
            Text("\(setting.explanation) Everyone in this chat sees that you turned it on. It can't stop a screenshot or another camera.")
        }
    }

    private func apply(_ setting: Disappearing) {
        if messages.isPicture { sampleSetting = setting; return }
        busy = true
        Task {
            await messages.changeTimer(setting, in: chat, forNewChats: useDefault)
            busy = false
        }
    }
}

enum LeaveChoice {
    static func candidates(_ members: [ChatMember], own: String?) -> [ChatMember] {
        guard let own, ChatRoster.level(of: own, in: members) >= ChannelPower.owner,
              ChatRoster.admins(members).count == 1 else { return [] }
        return members.filter { !$0.invited && $0.id != own }
    }

    @MainActor static func confirm(chat: ChatModel, messages: MessagesModel, selected: String?) async -> Bool {
        guard !messages.isPicture, chat.ownUserID == messages.userID, messages.userID != nil else { return false }
        let generation = messages.generation
        if chat.isGroup {
            let members = await chat.loadMembers()
            guard generation == messages.generation, !Task.isCancelled else { return false }
            guard members.contains(where: { $0.id == chat.ownUserID }) else { return false }
            let choices = candidates(members, own: chat.ownUserID)
            if !choices.isEmpty {
                guard let selected, choices.contains(where: { $0.id == selected }),
                      await chat.setAdmin(selected, to: true) else { return false }
            }
        }
        guard generation == messages.generation, chat.ownUserID == messages.userID, !Task.isCancelled else { return false }
        return await messages.leave(chat.chatID)
    }
}

struct LeaveChatSheet: View {
    let chat: ChatModel
    let messages: MessagesModel
    let onLeft: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: String?
    @State private var candidates: [ChatMember] = []
    @State private var ownerWarning: String?
    @State private var busy = true
    @State private var error: String?

    var body: some View {
        VStack(spacing: Space.s4) {
            ScrollView {
                VStack(spacing: Space.s4) {
                    Text(candidates.isEmpty ? "The others will see that you left. You won’t get new messages unless someone adds you again." : "The others will see that you left. You’re the only admin, so pick someone first.")
                        .font(Typeface.caption).multilineTextAlignment(.center).foregroundStyle(Theme.current.textSecondary.color)
                    if let ownerWarning {
                        Text(ownerWarning).font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
                    }
                    if !candidates.isEmpty {
                        GlassGroup {
                            ForEach(candidates) { person in
                                if person.id != candidates.first?.id { RowLine() }
                                RecipientChoice(name: messages.people.name(ofMatrixID: person.id), photo: messages.people.profile(ofMatrixID: person.id)?.photo, selected: selected == person.id) { selected = person.id }
                            }
                        }
                    }
                    if let error { Text(error).foregroundStyle(Theme.current.danger.color) }
                }
            }
            HeaderPill("Leave", expands: true, isDestructive: true) {
                if messages.isPicture { dismiss(); return }
                busy = true
                Task {
                    if await LeaveChoice.confirm(chat: chat, messages: messages, selected: selected) {
                        dismiss()
                        onLeft()
                    } else {
                        error = chat.notice ?? messages.notice ?? "Couldn’t leave. Check the members and try again."
                        await reload()
                    }
                }
            }.disabled(busy || (!candidates.isEmpty && selected == nil))
        }
        .padding(Space.s4)
        .sheetHeader("Leave \(chat.title)?", isCloseDisabled: busy, onClose: { dismiss() })
        .interactiveDismissDisabled(busy)
        .presentationDetents([.fraction(0.46), .large])
        .presentationDragIndicator(.visible)
        .task { await reload() }
    }

    private func reload() async {
        let members = chat.isGroup ? await chat.loadMembers() : []
        candidates = LeaveChoice.candidates(members, own: chat.ownUserID)
        if !messages.isPicture, ChatRoster.level(of: chat.ownUserID, in: members) >= ChannelPower.owner {
            ownerWarning = "An admin can run the chat, but only the creator can change who the admins are."
        }
        selected = messages.isPicture ? candidates.first?.id : nil
        busy = false
    }
}


extension Disappearing {
    var choiceTitle: String {
        self == .afterViewing ? label : label.replacingOccurrences(of: "After ", with: "")
    }
}


extension MessagesModel {
    func changeTimer(_ setting: Disappearing, in chat: ChatModel, forNewChats: Bool) async {
        guard !isPicture, let userID, chat.ownUserID == userID else { return }
        await chat.setDisappearing(setting)
        if forNewChats, self.userID == userID, chat.disappearing == setting { setNewChatsDisappear(setting) }
    }
}

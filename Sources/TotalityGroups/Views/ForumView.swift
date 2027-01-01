import SwiftUI
import TotalityCore
import TotalityUI

/// The forum in place of the chat channels.
struct ForumView: View {
    @Bindable var model: GroupsModel
    let group: Group
    @State private var forum: Forum?
    @State private var problem: String?
    @State private var answeredOnly = false
    @State private var tags = Set<String>()
    @State private var opened: Forum.Item?

    var body: some View {
        if !group.channels.contains(where: { $0.kind == .forum }) && !group.listingIncomplete {
            if model.ownRole(in: group) == .owner {
                HeaderPill("Set up the forum", isProminent: true) { Task { await model.setUpForum(in: group) } }
                    .disabled(model.isWorking)
            } else {
                EmptyCard("The owner hasn't set up the forum yet.", systemImage: "text.bubble")
            }
        } else {
            VStack(alignment: .leading, spacing: Space.s3) {
                if let problem {
                    EmptyCard("Forum couldn't load", systemImage: "exclamationmark.circle", detail: problem) {
                        HeaderPill("Try again") { Task { await model.load() } }
                    }
                } else if let forum = model.withWaiting(forum ?? model.savedForum(of: group), in: group) {
                    if forum.hasUnreadable {
                        StateBanner("Some posts couldn't be opened on this device.", systemImage: "lock")
                    }
                    list(forum)
                } else {
                    PageShape(.list)
                }
            }
            .offersAdd("New topic", isShown: model.canWrite(.forum, in: group)) { model.makingTopic = true }
            .task(id: "\(model.forumRevision) \(model.isSaved(group)) \(model.phase == .loading)") {
                if model.isSaved(group) {
                    forum = model.savedForum(of: group)
                    if forum != nil { problem = nil; openLink() } else { problem = model.savedProblem }
                    return
                }
                do {
                    let result = try await model.forum(in: group)
                    guard !Task.isCancelled else { return }
                    forum = result
                    problem = nil
                    openLink()
                } catch {
                    guard !Task.isCancelled else { return }
                    forum = nil
                    opened = nil
                    problem = GroupsModel.describe(error)
                }
            }
            .onChange(of: model.linkedReply) { openLink() }
            .sheet(item: $opened, onDismiss: { model.linkedReply = nil }) { topic in
                ForumTopicView(model: model, group: group, forum: $forum, id: topic.id)
            }
            .sheet(isPresented: $model.makingTopic) {
                ForumEditor(model: model, group: group, existing: forum?.tags ?? [])
            }
        }
    }

    private func openLink() {
        guard let forum, let id = model.linkedTopic else { return }
        model.linkedTopic = nil
        guard let reply = model.linkedReply, reply == id || forum.items[reply]?.topic == id else {
            model.notice = "That reply isn't available."
            return
        }
        opened = forum.items[id]
    }

    @ViewBuilder private func list(_ forum: Forum) -> some View {
        let filter = answeredOnly ? .answered : model.forumSort
        let topics = forum.topics(filter, tags: tags)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.s2) {
                FilterPill("All", isSelected: tags.isEmpty && !answeredOnly && model.forumSort != .unanswered) {
                    tags = []; answeredOnly = false
                    if model.forumSort == .unanswered { model.forumSort = .popular }
                }
                ForEach(forum.tags, id: \.self) { tag in
                    FilterPill(tag, isSelected: tags.contains(tag)) {
                        if tags.contains(tag) { tags.remove(tag) } else { tags.insert(tag) }
                    }
                }
                FilterPill("Answered", isSelected: answeredOnly) { answeredOnly.toggle() }
            }
        }
        .scrollClipDisabled()
        if topics.isEmpty {
            if tags.isEmpty && (filter == .popular || filter == .new) {
                EmptyCard("No topics yet", systemImage: "text.bubble")
            } else {
                let names = tags.sorted().formatted(.list(type: .and))
                let kind = filter == .unanswered ? "unanswered " : filter == .answered ? "answered " : ""
                EmptyCard("No " + kind + (names.isEmpty ? "" : names + " ") + "topics", systemImage: "line.3.horizontal.decrease") {
                    HeaderPill("Clear filters") { tags = []; answeredOnly = false; model.forumSort = .popular }
                }
            }
        }
        if !topics.isEmpty {
            LazyVStack(spacing: Space.s3) {
                ForEach(topics) { topic in
                    row(topic, forum: forum)
                    if topic.id != topics.last?.id { Divider() }
                }
            }
            .itemCard()
        }
    }

    private func row(_ topic: Forum.Item, forum: Forum) -> some View {
        let theme = Theme.current
        let count = forum.replyCount(topic.id)
        let line = Self.detail(topic, answeredBy: topic.answer.flatMap { forum.items[$0]?.author })
        return Button { opened = topic } label: {
            HStack(spacing: Space.s3) {
                Image(systemName: topic.lockedBy == nil ? "bubble" : "lock")
                    .font(Typeface.body).fixedIcon().padding(Space.s2)
                    .background(RoundedRectangle(cornerRadius: Space.s2).stroke(theme.textSecondary.color.opacity(0.35)))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(topic.title ?? "").font(Typeface.headline)
                    Text(line).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    if model.isWaitingPost(topic.id) { WaitingMark() }
                }
                Spacer(minLength: Space.s2)
                Text("\(count)").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    .accessibilityLabel(count == 1 ? "1 reply" : "\(count) replies")
            }
            .foregroundStyle(theme.textPrimary.color)
            .multilineTextAlignment(.leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
    }

    /// The line under a topic's title: its tags, then whether it's locked or who answered it.
    static func detail(_ topic: Forum.Item, answeredBy: String?) -> String {
        var parts = topic.tags
        if topic.lockedBy != nil { parts.append("Locked") }
        else if let answeredBy { parts.append("Answered by \(answeredBy)") }
        return parts.isEmpty ? topic.author : parts.joined(separator: " · ")
    }
}

/// New topics and author edits share the same fields and tag rules.
struct ForumEditor: View {
    let model: GroupsModel
    let group: Group
    let existing: [String]
    let item: Forum.Item?
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var tags: [String] = []
    @State private var newTag = ""
    @State private var adding = false
    @State private var text = ""
    @State private var posting = false
    @State private var problem: String?
    @FocusState private var writing: Bool
    /// The handed-back words on screen, kept until they're posted or thrown away.
    @State private var restored: UUID?

    init(model: GroupsModel, group: Group, existing: [String], item: Forum.Item? = nil) {
        self.model = model
        self.group = group
        self.existing = existing
        self.item = item
        _title = State(initialValue: item?.title ?? "")
        _tags = State(initialValue: item?.tags ?? [])
        _text = State(initialValue: item?.body ?? "")
    }

    private var isReply: Bool { item?.topic != nil }
    private var heading: String { item == nil ? "New topic" : (isReply ? "Edit reply" : "Edit topic") }
    private var valid: Bool {
        guard text.count <= 20_000 else { return false }
        return isReply ? !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty : ForumPost.label(trimmed, limit: 120)
    }

    private var trimmed: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s3) {
            ModuleHeader(heading, backTitle: "Cancel", onBack: {
                if let restored { Task { await model.dropDraft(restored) } }
                dismiss()
            }) {
                HeaderPill(item == nil ? "Post" : "Save", isProminent: true) { post() }
                    .disabled(posting || !valid)
            }
            .padding(.bottom, Space.s1)
            PageScroll {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if !isReply {
                        TextField("", text: $title, prompt: placeholder("Title"))
                            .font(Typeface.headline).raisedField()
                        SectionLabel("Tags")
                        tagPicker
                    }
                    MentionEditor(text: $text, active: writing) { value in
                        TextField("", text: value, prompt: placeholder(isReply ? "Reply" : "What do you want to ask or share?"), axis: .vertical)
                            .focused($writing).font(Typeface.body).lineLimit(5...).raisedField(.block)
                    }
                    Text("Topics and replies are end-to-end encrypted. Only \(group.name)'s members can read them.")
                        .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    if trimmed.count > 120 || text.count > 20_000 {
                        StateBanner(isReply ? "Use up to 20,000 characters." : "Use up to 120 characters for the title and 20,000 for the body.", systemImage: "exclamationmark.circle")
                    }
                    if let problem { StateBanner(problem, systemImage: "exclamationmark.circle") }
                }
            }
            .topScrollFade()
        }
        .headerPageInsets()
        .foregroundStyle(theme.textPrimary.color)
        .background(Backdrop().ignoresSafeArea())
        .interactiveDismissDisabled(posting)
    }

    private var tagPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.s2) {
                ForEach(existing + tags.filter { !existing.contains($0) }, id: \.self) { tag in
                    FilterPill(tag, isSelected: tags.contains(tag)) {
                        if tags.contains(tag) { tags.removeAll { $0 == tag } } else { tags.append(tag) }
                    }
                    .disabled(tags.count >= 3 && !tags.contains(tag))
                }
                if !group.adminTags || model.ownRole(in: group)?.manages == true {
                    FilterPill("+ New tag", isSelected: false) { newTag = ""; adding = true }
                        .disabled(tags.count >= 3)
                }
            }
        }
        .scrollClipDisabled()
        .alert("New tag", isPresented: $adding) {
            TextField("Tag", text: $newTag)
            Button("Add") {
                tags.append(existing.first { $0.lowercased() == newTag.lowercased() } ?? newTag)
            }
            .disabled(!ForumPost.label(newTag, limit: 24) || tags.contains { $0.lowercased() == newTag.lowercased() })
            Button("Cancel", role: .cancel) {}
        }
        .onAppear {
            guard item == nil, title.isEmpty, text.isEmpty, let kept = model.returnedDraft(in: group, topic: nil) else { return }
            (restored, title, tags, text) = (kept.id, kept.title, kept.tags, kept.body)
        }
    }

    private func post() {
        posting = true
        let post = ForumPost(kind: item == nil ? .topic : .edit, id: item?.id ?? UUID(),
                             title: isReply ? nil : trimmed, tags: isReply ? nil : tags, body: text)
        Task {
            defer { posting = false }
            do {
                try await model.submit(post, in: group)
                if let restored { await model.dropDraft(restored) }
                dismiss()
            } catch { problem = GroupsModel.describe(error) }
        }
    }
}

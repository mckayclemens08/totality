import SwiftUI
import TotalityCore
import TotalityUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// One question, its marked answer and the conversation below it.
struct ForumTopicView: View {
    let model: GroupsModel
    let group: Group
    @Binding var forum: Forum?
    let id: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var editing: Forum.Item?
    @State private var quote: Forum.Item?
    @State private var deleting = false
    @State private var draft = Forum.ReplyDraft()
    @State private var sending = false
    @State private var problem: String?
    @FocusState private var writing: Bool
    @State private var restored: UUID?

    private var theme: Theme { .current }
    private var channels: [GroupChannel] { model.channels(of: group).filter { $0.kind == .text } }

    private func manages(_ item: Forum.Item) -> Bool {
        item.author == model.ownUsername || model.ownRole(in: group)?.manages == true
    }

    var body: some View {
        VStack(spacing: Space.s3) {
            if let problem { StateBanner(problem, systemImage: "exclamationmark.circle") }
            if let forum = model.withWaiting(forum, in: group), let topic = forum.items[id] {
                let replies = forum.replies(to: topic)
                header(topic, replies: replies.count)
                discussion(topic, replies: replies)
                composer(topic)
                    .sheet(isPresented: $deleting) { deleteSheet(topic, count: replies.count) }
            } else {
                EmptyCard("This topic was removed", systemImage: "text.bubble") {
                    HeaderPill("Back") { dismiss() }
                }
            }
        }
        .headerPageInsets()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(theme.textPrimary.color)
        .background(Backdrop().ignoresSafeArea())
        // A reply that couldn't be sent comes back to its topic.
        .task(id: model.returnedDraft(in: group, topic: id)) {
            guard draft.text.isEmpty, let kept = model.returnedDraft(in: group, topic: id) else { return }
            (restored, draft.text) = (kept.id, kept.body)
        }
        .sheet(item: $editing) { item in
            ForumEditor(model: model, group: group, existing: forum?.tags ?? [], item: item)
        }
        .confirmationDialog("Quote in chat", isPresented: Binding(
            get: { quote != nil }, set: { if !$0 { quote = nil } }
        ), titleVisibility: .visible, presenting: quote) { reply in
            ForEach(channels) { channel in
                Button("#\(channel.name)") {
                    let text = "“\(MentionText.collapse(reply.body).shown)” — @\(reply.author)\n\(link(reply))"
                    if model.quoteInChannel?(channel.room, "#\(channel.name)", text) == true { dismiss() }
                    else { problem = "Chat isn't available yet. Try again." }
                }
            }
        }
    }

    private func header(_ topic: Forum.Item, replies: Int) -> some View {
        ModuleHeader(topic.title ?? "", subtitle: replies == 1 ? "1 reply" : "\(replies) replies",
                     backTitle: "Back", onBack: { dismiss() }) {
            HeaderMenu("More for this topic", systemImage: "ellipsis") {
                Button("Quote in chat", systemImage: "quote.opening") { quote = topic }.disabled(channels.isEmpty)
                Button("Copy link", systemImage: "link") { copy(topic) }
                if manages(topic) && !model.isWaitingPost(topic.id) {
                    if topic.lockedBy == nil && topic.author == model.ownUsername {
                        Button("Edit", systemImage: "square.and.pencil") { editing = topic }
                    }
                    Button(topic.lockedBy == nil ? "Lock" : "Unlock", systemImage: "lock") {
                        send(ForumPost(kind: .lock, topic: id, locked: topic.lockedBy == nil))
                    }
                    Button("Delete", systemImage: "trash", role: .destructive) { deleting = true }
                }
            }
            .disabled(sending)
        }
    }

    private func discussion(_ topic: Forum.Item, replies: [Forum.Item]) -> some View {
        let answer = replies.first { $0.id == topic.answer }
        let others = replies.filter { $0.id != answer?.id }
        return ScrollViewReader { scroller in
            PageScroll {
                LazyVStack(alignment: .leading, spacing: Space.s3) {
                    Text(topic.title ?? "").font(Typeface.screenTitle).accessibilityAddTraits(.isHeader)
                    Text(([topic.author, ActivitySections.when(topic.date, now: .now)] + topic.tags
                          + (topic.edited ? ["Edited"] : [])).joined(separator: " · "))
                        .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    if !topic.body.isEmpty { Text(MentionText.attributed(topic.body).linkingAddresses(webOnly: true)).font(Typeface.body) }
                    if model.isWaitingPost(topic.id) { WaitingMark() }
                    if let answer {
                        VStack(alignment: .leading, spacing: Space.s2) {
                            Label("Answer", systemImage: "checkmark").font(Typeface.callout)
                                .accessibilityLabel("Marked answer by \(topic.markedBy ?? topic.author)")
                            row(answer, topic: topic, showsFace: false)
                        }
                        .itemCard()
                        .id(answer.id)
                    }
                    if !others.isEmpty {
                        VStack(alignment: .leading, spacing: Space.s3) {
                            ForEach(others) { reply in
                                row(reply, topic: topic, showsFace: true)
                                    .padding(.leading, reply.parent == nil || reply.parent == answer?.id ? 0 : Space.s5 + Space.s1)
                                    .id(reply.id)
                                if reply.id != others.last?.id { Divider() }
                            }
                        }
                        .itemCard()
                    }
                }
            }
            .onAppear {
                if let reply = model.linkedReply { scroller.scrollTo(reply, anchor: .center) }
            }
        }
    }

    private func byline(_ item: Forum.Item) -> String {
        let age = item.date.ago(.numeric, unitsStyle: .abbreviated)
        return "\(item.author) · \(age)" + (item.edited ? " · Edited" : "")
    }

    /// One reply. Holding it offers what can be done with it.
    private func row(_ reply: Forum.Item, topic: Forum.Item, showsFace: Bool) -> some View {
        HStack(alignment: .top, spacing: Space.s3) {
            if showsFace { MemberFace(reply.author, diameter: Space.s6).accessibilityHidden(true) }
            VStack(alignment: .leading, spacing: Space.s1) {
                if showsFace { Text(byline(reply)).font(Typeface.headline) }
                Text(MentionText.attributed(reply.body).linkingAddresses(webOnly: true)).font(Typeface.body)
                if !showsFace { Text(byline(reply)).font(Typeface.caption).foregroundStyle(theme.textSecondary.color) }
                if model.isWaitingPost(reply.id) { WaitingMark() }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .contextMenu {
            if !model.isWaitingPost(reply.id) && !sending {
                if topic.lockedBy == nil && model.canWrite(.forum, in: group) {
                    Button("Reply", systemImage: "arrowshape.turn.up.left") { draft.parent = reply; writing = true }
                }
                if topic.lockedBy == nil && reply.author == model.ownUsername {
                    Button("Edit", systemImage: "square.and.pencil") { editing = reply }
                }
                if topic.lockedBy == nil && manages(topic) {
                    let marked = topic.answer == reply.id
                    Button(marked ? "Clear answer" : "Mark as answer", systemImage: "checkmark") {
                        send(ForumPost(kind: .answer, topic: id, reply: marked ? nil : reply.id))
                    }
                }
                Button("Quote in chat", systemImage: "quote.opening") { quote = reply }.disabled(channels.isEmpty)
                Button("Copy link", systemImage: "link") { copy(reply) }
                if manages(reply) {
                    Button("Delete", systemImage: "trash", role: .destructive) { send(ForumPost(kind: .remove, id: reply.id)) }
                }
            }
        }
    }

    @ViewBuilder private func composer(_ topic: Forum.Item) -> some View {
        if let name = topic.lockedBy {
            if !draft.text.isEmpty {
                Text(MentionText.attributed(draft.text)).font(Typeface.body).textSelection(.enabled).lineLimit(5).itemCard()
            }
            Label("Locked by \(name)", systemImage: "lock").font(Typeface.callout).itemCard()
        } else if !model.canWrite(.forum, in: group) {
            if model.isSettled(.forum, in: group) {
                Label("You can read this forum but not post", systemImage: "eye").font(Typeface.callout).itemCard()
            } else {
                Label("Changing to read only", systemImage: "clock").font(Typeface.callout).itemCard()
            }
        } else {
            if let parent = draft.parent {
                HStack(spacing: Space.s2) {
                    Text("Replying to \(parent.author)").font(Typeface.caption)
                    Spacer()
                    Button("Cancel") { draft.parent = nil }
                        .buttonStyle(TextPress())
                        .font(Typeface.caption)
                        .disabled(sending)
                }
            }
            HStack(spacing: Space.s2) {
                MentionEditor(text: $draft.text, active: writing) { value in
                    TextField("", text: value, prompt: placeholder("Reply to the topic"), axis: .vertical)
                        .font(Typeface.body).focused($writing).lineLimit(1...5)
                }
                HeaderPill("Send", systemImage: "arrow.up", isProminent: true, iconOnly: true) {
                    send(ForumPost(kind: .reply, id: UUID(), topic: id, parent: draft.parent?.id, body: draft.text))
                }
                .disabled(sending || draft.text.count > 20_000 || draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .raisedField()
            .disabled(sending)
        }
    }

    private func deleteSheet(_ topic: Forum.Item, count: Int) -> some View {
        VStack(spacing: Space.s4) {
            Text("Delete “\(topic.title ?? "")”?").font(Typeface.title)
            let replies = count == 1 ? "1 reply" : "\(count) replies"
            Text("The topic and its \(replies) are removed for everyone in \(group.name). This can't be undone.")
                .font(Typeface.body)
            HeaderPill("Lock instead", isProminent: true, expands: true) {
                deleting = false
                if topic.lockedBy == nil { send(ForumPost(kind: .lock, topic: id, locked: true)) }
            }
            Button("Delete topic", role: .destructive) {
                deleting = false
                send(ForumPost(kind: .remove, id: id))
            }
            .font(Typeface.callout).foregroundStyle(theme.danger.color)
            .buttonStyle(TextPress())
            HeaderPill("Cancel", expands: true) { deleting = false }
        }
        .foregroundStyle(theme.textPrimary.color)
        .padding(Space.s4)
        .fitsItsSheet()
        .halfSheet()
        .presentationBackground { Backdrop() }
    }

    private func send(_ post: ForumPost) {
        guard !sending else { return }
        sending = true
        problem = nil
        Task {
            defer { sending = false }
            do {
                let waits = try await model.submit(post, in: group)
                if post.kind == .reply, let restored { await model.dropDraft(restored) }
                if post.kind == .reply && waits {
                    draft = Forum.ReplyDraft()
                } else if post.kind == .reply {
                    let refreshed = try await model.forum(in: group)
                    forum = refreshed
                    problem = draft.confirm(post, in: refreshed)
                }
                if post.kind == .remove && post.id == id { dismiss() }
            } catch {
                let reason = GroupsModel.describe(error)
                problem = post.kind == .reply ? "Your reply wasn't added: \(reason)" : reason
            }
        }
    }

    private func link(_ reply: Forum.Item) -> String {
        var parts = URLComponents()
        parts.scheme = "totality"
        parts.host = "forum"
        parts.path = "/\(id)/\(reply.id)"
        parts.queryItems = [URLQueryItem(name: "room", value: group.room)]
        return parts.string ?? ""
    }

    private func copy(_ reply: Forum.Item) {
        Clipboard.copy(link(reply))
    }
}

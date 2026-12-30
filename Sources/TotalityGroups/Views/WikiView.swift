import SwiftUI
import TotalityCore
import TotalityUI

struct WikiView: View {
    let model: GroupsModel
    let group: Group
    @State private var opened: Selection?
    @State private var making = false

    private struct Selection: Identifiable {
        let channel: GroupChannel
        let id: UUID
    }

    var body: some View {
        let owner = model.ownRole(in: group) == .owner
        let shared = group.channels.first { $0.kind == .wiki }
        let admins = group.channels.first { $0.kind == .adminWiki }
        VStack(alignment: .leading, spacing: Space.s3) {
            if owner && (shared == nil || admins == nil) && !group.listingIncomplete {
                HeaderPill("Set up the wiki", isProminent: true) { Task { await model.setUpWiki(in: group) } }
                    .disabled(model.isWorking)
            }
            if let shared {
                let restricted = model.ownRole(in: group)?.manages == true || model.isSaved(group) ? admins : nil
                let isEmpty = model.shownWiki(shared, in: group)?.pages.isEmpty == true &&
                    (restricted.flatMap { model.shownWiki($0, in: group) }?.pages.isEmpty ?? true)
                listing(shared)
                    .offersAdd("New page", isShown: !isEmpty && model.canPost(in: shared, of: group) && model.shownWiki(shared, in: group) != nil) { making = true }
                if let restricted { listing(restricted) }
                if isEmpty {
                    EmptyCard("No pages yet", systemImage: "book") {
                        if model.canPost(in: shared, of: group) { HeaderPill("New page", isProminent: true) { making = true } }
                    }
                }
            } else if group.listingIncomplete {
                retry
            } else if !owner {
                EmptyCard("The owner hasn't set up the wiki yet", systemImage: "book")
            }
        }
        .foregroundStyle(Theme.current.textPrimary.color)
        .sheet(isPresented: $making) {
            if let shared {
                WikiEditor(model: model, group: group, channel: shared, page: nil)
            }
        }
        .sheet(item: $opened) { selection in
            WikiDetail(model: model, group: group, channel: selection.channel, id: selection.id)
        }
    }

    private var retry: some View {
        EmptyCard("Wiki couldn't load", systemImage: "exclamationmark.circle") {
            HeaderPill("Try again") { Task { await model.load() } }
        }
    }

    @ViewBuilder private func listing(_ channel: GroupChannel) -> some View {
        if model.shownChannels(of: group).contains(channel), let wiki = model.shownWiki(channel, in: group) {
            if wiki.hasUnreadable { StateBanner("Some pages couldn't be opened.", systemImage: "lock") }
            ForEach(wiki.tree) { row in
                Button {
                    opened = Selection(channel: channel, id: row.id)
                } label: {
                    GroupPageRow(row.page.title, systemImage: channel.kind == .adminWiki ? "lock" : "doc.text")
                }
                .buttonStyle(SoftPress())
                .padding(.leading, CGFloat(min(row.depth, 8)) * Space.s3)
            }
        } else if model.wikiFailures.contains(channel.room) || !model.shownChannels(of: group).contains(channel) || model.isSaved(group) {
            retry
        } else {
            LoadingCard("Wiki", status: "Opening pages")
        }
    }
}

struct WikiDetail: View {
    let model: GroupsModel
    let group: Group
    let channel: GroupChannel
    let id: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false
    @State private var moving = false
    @State private var removing = false
    @State private var changing = false
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        VStack(spacing: Space.s4) {
            if let wiki = model.shownWiki(channel, in: group), let page = wiki.pages[id] {
                ModuleHeader("Page", backTitle: "Close", onBack: { dismiss() }) {
                    if model.canPost(in: channel, of: group) {
                        HeaderPill("Edit") { editing = true }
                        if model.ownRole(in: group)?.manages == true || page.author == model.ownUsername {
                            menu
                        }
                    }
                }
                if let problem { StateBanner(problem, systemImage: "exclamationmark.circle") }
                PageScroll {
                    VStack(alignment: .leading, spacing: Space.s4) {
                        Text(page.title).font(Typeface.display)
                        ArticleMarkdown(page.body)
                    }
                    .itemCard()
                }
                .topScrollFade()
                .sheet(isPresented: $editing) {
                    WikiEditor(model: model, group: group, channel: channel, page: page)
                }
                .sheet(isPresented: $moving) {
                    WikiMove(wiki: wiki, page: page) { post in
                        moving = false
                        perform { try await model.send(post, in: group, channel: channel) }
                    }
                }
            } else {
                EmptyCard("Page unavailable", systemImage: "book") { HeaderPill("Back") { dismiss() } }
            }
        }
        .disabled(busy)
        .headerPageInsets()
        .foregroundStyle(Theme.current.textPrimary.color)
        .background(Backdrop().ignoresSafeArea())
    }

    private var menu: some View {
        let admins = channel.kind == .adminWiki
        let action = admins ? "Make everyone" : "Make admins only"
        return HeaderMenu("Page options", systemImage: "ellipsis") {
            Button("Move", systemImage: "folder") { moving = true }
            if model.ownRole(in: group)?.manages == true {
                Button(admins ? "Everyone" : "Admins only", systemImage: admins ? "person.2" : "lock") {
                    changing = true
                }
            }
            Button("Remove", systemImage: "trash", role: .destructive) { removing = true }
        }
        .confirmationDialog(action, isPresented: $changing, titleVisibility: .visible) {
            Button(action) {
                perform(close: true) { try await model.changeAccess(id, in: group, from: channel) }
            }
        } message: {
            Text("Earlier versions stay readable to people who could open the page before.")
        }
        .confirmationDialog("Remove this page?", isPresented: $removing, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                perform(close: true) {
                    try await model.send(WikiPost(kind: .removePage, id: id), in: group, channel: channel)
                }
            }
        }
    }

    private func perform(close: Bool = false, _ work: @escaping @MainActor () async throws -> Void) {
        busy = true
        Task {
            defer { busy = false }
            do {
                try await work()
                if close { dismiss() }
            } catch { problem = GroupsModel.describe(error) }
        }
    }
}

private struct WikiMove: View {
    let wiki: Wiki
    let page: Wiki.Page
    let move: (WikiPost) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var parent: UUID?
    @State private var order = 0

    var body: some View {
        VStack(spacing: Space.s4) {
            ModuleHeader("Move", backTitle: "Cancel", onBack: { dismiss() }) {
                HeaderPill("Move", isProminent: true) {
                    move(WikiPost(kind: .movePage, id: page.id, parent: parent, order: order))
                }
            }
            PickerRow("Parent", selection: $parent) {
                Text("Top level").tag(UUID?.none)
                ForEach(wiki.tree.filter { $0.id != page.id }) { row in
                    Text(row.page.title).tag(Optional(row.id))
                }
            }
            .itemCard()
            Stepper("Order · \(order)") {
                if order < Int.max { order += 1 }
            } onDecrement: {
                if order > Int.min { order -= 1 }
            }
            .itemCard()
            Spacer()
        }
        .onAppear { parent = page.parent; order = page.order }
        .headerPageInsets()
        .background(Backdrop().ignoresSafeArea())
    }
}

private struct WikiEditor: View {
    let model: GroupsModel
    let group: Group
    let channel: GroupChannel
    let page: Wiki.Page?
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var problem: String?

    var body: some View {
        VStack(spacing: Space.s3) {
            ModuleHeader(page == nil ? "New page" : "Edit page", backTitle: "Cancel", onBack: { dismiss() }) { EmptyView() }
            .padding(.bottom, Space.s1)
            if let editor = model.documentEditor, let wiki = model.wikis[channel.room],
               page == nil || page.flatMap({ wiki.pages[$0.id] }) != nil {
                TextField("Title", text: $title, prompt: .prompt("Title")).font(Typeface.title).raisedField()
                if let problem { StateBanner(problem, systemImage: "exclamationmark.circle") }
                editor.editor(markdown: page?.body ?? "") { text in
                    let post = WikiPost(kind: .page, id: page?.id ?? UUID(), parent: page?.parent,
                                        title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                                        body: text, order: page?.order ?? wiki.pages.count)
                    do {
                        try await model.send(post, in: group, channel: channel, editing: page != nil)
                        dismiss()
                    } catch { problem = GroupsModel.describe(error) }
                }
            } else {
                EmptyCard("Editor unavailable", systemImage: "exclamationmark.circle")
            }
        }
        .onAppear { title = page?.title ?? "" }
        .headerPageInsets()
        .foregroundStyle(Theme.current.textPrimary.color)
        .background(Backdrop().ignoresSafeArea())
    }
}

/// One page or document in a group's list: its kind, its name, anything to note, and a chevron.
struct GroupPageRow: View {
    let title: String
    let systemImage: String
    let note: String?
    /// Whether it's ticked, while choosing. Nil when it opens instead.
    let isChosen: Bool?

    init(_ title: String, systemImage: String, note: String? = nil, isChosen: Bool? = nil) {
        self.title = title
        self.systemImage = systemImage
        self.note = note
        self.isChosen = isChosen
    }

    var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s3) {
            if let isChosen {
                Image(systemName: isChosen ? "checkmark.circle.fill" : "circle")
                    .font(Typeface.callout)
                    .foregroundStyle(isChosen ? theme.accent.color : theme.textSecondary.color)
                    .fixedIcon()
                    .frame(width: Space.s5)
                    .accessibilityHidden(true)
            }
            Image(systemName: systemImage)
                .font(Typeface.callout)
                .foregroundStyle(theme.textSecondary.color)
                .fixedIcon()
                .frame(width: Space.s5)
                .accessibilityHidden(true)
            Text(title)
                .font(Typeface.callout)
                .foregroundStyle(theme.textPrimary.color)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            if let note {
                Text(note)
                    .font(Typeface.micro)
                    .foregroundStyle(theme.textSecondary.color)
                    .padding(.horizontal, Space.s2)
                    .padding(.vertical, Space.s1)
                    .background(theme.textPrimary.color.opacity(Glass.chip), in: Capsule())
            }
            if isChosen == nil {
                Image(systemName: "chevron.right")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textTertiary.color)
                    .accessibilityHidden(true)
            }
        }
        .itemCard()
    }
}

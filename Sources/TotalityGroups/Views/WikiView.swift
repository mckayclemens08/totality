import SwiftUI
import TotalityCore
import TotalityUI

/// Where in the Wiki someone is: one page, or the list of pages when `id` is nil.
struct WikiPagePlace: Identifiable, Hashable {
    let channel: GroupChannel?
    let id: UUID?
    /// What it's called where it's listed.
    var title = "Wiki"

    /// A wiki with one top page opens on it. Anything else opens on the list of top pages.
    @MainActor static func front(of channels: [GroupChannel], in group: Group, model: GroupsModel) -> Self {
        let tops = channels.flatMap { channel in
            (model.shownWiki(channel, in: group)?.tree ?? []).filter { $0.depth == 0 }.map { (channel, $0.page) }
        }
        guard tops.count == 1, let (channel, page) = tops.first else { return Self(channel: nil, id: nil) }
        return Self(channel: channel, id: page.id, title: page.title)
    }
}

struct WikiView: View {
    let model: GroupsModel
    let group: Group
    @Binding var opened: WikiPagePlace?
    @State private var making = false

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
                if isEmpty {
                    EmptyCard("No pages yet", systemImage: "book") {
                        if model.canPost(in: shared, of: group) { HeaderPill("New page", isProminent: true) { making = true } }
                    }
                } else if model.canPost(in: shared, of: group), model.shownWiki(shared, in: group) != nil {
                    HeaderPill("New page", systemImage: "plus", expands: true) { making = true }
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
    }

    private var retry: some View {
        EmptyCard("Wiki couldn't load", systemImage: "exclamationmark.circle") {
            HeaderPill("Try again") { Task { await model.load() } }
        }
    }

    @ViewBuilder private func listing(_ channel: GroupChannel) -> some View {
        if model.shownChannels(of: group).contains(channel), let wiki = model.shownWiki(channel, in: group) {
            if wiki.hasUnreadable { StateBanner("Some pages couldn't be opened.", systemImage: "lock") }
            if !wiki.tree.isEmpty {
                LazyVStack(spacing: 0) {
                    ForEach(wiki.tree) { row in
                        Button {
                            opened = WikiPagePlace(channel: channel, id: row.id)
                        } label: {
                            GroupDocCardRow(row.page.title, systemImage: channel.kind == .adminWiki ? "lock" : "doc.text",
                                            color: GroupDocLook.Tone.doc.color)
                        }
                        .buttonStyle(SoftPress())
                        .padding(.leading, CGFloat(min(row.depth, 8)) * Space.s3)
                        if row.id != wiki.tree.last?.id { RowLine() }
                    }
                }
                .docsCard()
            }
        } else if model.wikiFailures.contains(channel.room) || !model.shownChannels(of: group).contains(channel) || model.isSaved(group) {
            retry
        } else {
            LoadingCard("Wiki", status: "Opening pages")
        }
    }
}

/// A page of the Wiki: its words, the pages inside it, and a way to add one (approved mockup, wiki).
struct WikiScreen: View {
    let model: GroupsModel
    let group: Group
    let start: WikiPagePlace
    @Environment(\.dismiss) private var dismiss
    /// Pages opened from this one, the newest last.
    @State private var below: [WikiPagePlace] = []
    @State private var editing = false
    @State private var making = false
    @State private var moving = false
    @State private var removing = false
    @State private var changing = false
    @State private var busy = false
    @State private var problem: String?

    @Environment(\.peopleFaces) private var faces

    static func authorName(_ username: String, shown: String?) -> String {
        if let shown, !shown.isEmpty, shown != username, shown != "@" + username { return shown }
        return username.prefix(1).uppercased() + username.dropFirst()
    }

    private var place: WikiPagePlace { below.last ?? start }

    private var channels: [GroupChannel] {
        model.shownChannels(of: group).filter { ($0.kind == .wiki || $0.kind == .adminWiki) && model.opens($0, in: group) }
    }

    static func rule(_ kind: ChannelKind) -> String { kind == .adminWiki ? "Admins only" : "Members can edit" }

    private func back() {
        problem = nil
        if below.isEmpty { dismiss() } else { below.removeLast() }
    }

    var body: some View {
        VStack(spacing: Space.s4) {
            if let channel = place.channel, let id = place.id {
                if channels.contains(channel), let wiki = model.shownWiki(channel, in: group), let page = wiki.pages[id] {
                    pageBody(page, of: wiki, in: channel)
                } else {
                    EmptyCard("Page unavailable", systemImage: "book") { HeaderPill("Back") { back() } }
                }
            } else {
                index
            }
        }
        .disabled(busy)
        .headerPageInsets()
        .clearsBottomBar()
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .foregroundStyle(Theme.current.textPrimary.color)
        .background(Backdrop().ignoresSafeArea())
        .sheet(isPresented: $making) {
            if let channel = place.channel ?? channels.first(where: { $0.kind == .wiki }) {
                WikiEditor(model: model, group: group, channel: channel, page: nil, parent: place.id)
            }
        }
    }

    @ViewBuilder private var index: some View {
        GroupDocsHeader("Wiki", back: back) { EmptyView() }
        PageScroll {
            VStack(spacing: Space.s4) {
                pages(channels.flatMap { channel in
                    (model.shownWiki(channel, in: group)?.tree ?? []).filter { $0.depth == 0 }.map { (channel, $0.page) }
                }, of: nil)
                newPage
            }
        }
    }

    @ViewBuilder private func pageBody(_ page: Wiki.Page, of wiki: Wiki, in channel: GroupChannel) -> some View {
        GroupDocsHeader(page.title, subtitle: Self.rule(channel.kind), back: back) {
            if model.canPost(in: channel, of: group) { menu(page, in: channel) }
        }
        if let problem { StateBanner(problem, systemImage: "exclamationmark.circle") }
        PageScroll {
            VStack(alignment: .leading, spacing: Space.s4) {
                Text(page.title).font(Typeface.display)
                ArticleMarkdown(page.body, bodyFont: Typeface.body)
                pages(wiki.tree.filter { $0.page.parent == page.id }.map { (channel, $0.page) }, of: wiki)
                newPage
            }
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
    }

    @ViewBuilder private func pages(_ list: [(GroupChannel, Wiki.Page)], of wiki: Wiki?) -> some View {
        if !list.isEmpty {
            LazyVStack(spacing: 0) {
                ForEach(list, id: \.1.id) { channel, page in
                    let inside = (wiki ?? model.shownWiki(channel, in: group))?.pages.values.filter { $0.parent == page.id }.count ?? 0
                    let note = inside == 1 ? "1 page inside" : inside > 1 ? "\(inside) pages inside"
                        : "\(Self.authorName(page.author, shown: faces?.shownName(of: page.author))), \(page.created.formatted(.dateTime.month(.abbreviated).day()))"
                    Button {
                        problem = nil
                        below.append(WikiPagePlace(channel: channel, id: page.id))
                    } label: {
                        GroupDocCardRow(page.title, subtitle: note, systemImage: channel.kind == .adminWiki ? "lock" : "doc.text",
                                        color: GroupDocLook.Tone.doc.color)
                    }
                    .buttonStyle(SoftPress())
                    .accessibilityElement(children: .combine)
                    .onAppear { if inside == 0 { faces?.want(page.author) } }
                    if page.id != list.last?.1.id { RowLine() }
                }
            }
            .docsCard()
        }
    }

    @ViewBuilder private var newPage: some View {
        if let channel = place.channel ?? channels.first(where: { $0.kind == .wiki }), model.canPost(in: channel, of: group) {
            HeaderPill("New page", systemImage: "plus", expands: true) { making = true }
        }
    }

    private func menu(_ page: Wiki.Page, in channel: GroupChannel) -> some View {
        let admins = channel.kind == .adminWiki
        let action = admins ? "Make everyone" : "Make admins only"
        let manages = model.ownRole(in: group)?.manages == true
        return HeaderMenu("Page options", systemImage: "ellipsis") {
            Button("Edit", systemImage: "pencil") { editing = true }
            if manages {
                Button("Everyone or admins only", systemImage: "eye") { changing = true }
            }
            if manages || page.author == model.ownUsername {
                Button("Move", systemImage: "folder") { moving = true }
                Button("Remove", systemImage: "trash", role: .destructive) { removing = true }
            }
        }
        .confirmationDialog(action, isPresented: $changing, titleVisibility: .visible) {
            Button(action) {
                perform(close: true) { try await model.changeAccess(page.id, in: group, from: channel) }
            }
        } message: {
            Text("Earlier versions stay readable to people who could open the page before.")
        }
        .confirmationDialog("Remove this page?", isPresented: $removing, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                perform(close: true) {
                    try await model.send(WikiPost(kind: .removePage, id: page.id), in: group, channel: channel)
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
                if close { back() }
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
    /// The page a new one goes inside.
    var parent: UUID?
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
                    let post = WikiPost(kind: .page, id: page?.id ?? UUID(), parent: page?.parent ?? (page == nil ? parent : nil),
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
        .fullSheet()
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

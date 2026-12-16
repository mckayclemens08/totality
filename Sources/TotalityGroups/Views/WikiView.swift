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
            if owner && (shared == nil || admins == nil) && !group.hasUnreadable {
                HeaderPill("Set up the wiki", isProminent: true) { Task { await model.setUpWiki(in: group) } }
                    .disabled(model.isWorking)
            }
            if let shared {
                let restricted = model.ownRole(in: group)?.manages == true ? admins : nil
                HeaderPill("Page", systemImage: "plus", isProminent: true) { making = true }
                    .disabled(model.wikis[shared.room] == nil)
                    .sheet(isPresented: $making) {
                        WikiEditor(model: model, group: group, channel: shared, page: nil)
                    }
                listing(shared)
                if let restricted { listing(restricted) }
                if model.wikis[shared.room]?.pages.isEmpty == true &&
                    (restricted.flatMap { model.wikis[$0.room] }?.pages.isEmpty ?? true) {
                    EmptyCard("No pages yet", systemImage: "book")
                }
            } else if group.hasUnreadable {
                retry
            } else if !owner {
                EmptyCard("The owner hasn't set up the wiki yet", systemImage: "book")
            }
        }
        .foregroundStyle(Theme.current.textPrimary.color)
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
        if model.channels(of: group).contains(channel), let wiki = model.wikis[channel.room] {
            if wiki.hasUnreadable { StateBanner("Some pages couldn't be opened.", systemImage: "lock") }
            ForEach(wiki.tree) { row in
                Button {
                    opened = Selection(channel: channel, id: row.id)
                } label: {
                    HStack(spacing: Space.s2) {
                        Image(systemName: channel.kind == .adminWiki ? "lock" : "doc.text")
                        Text(row.page.title).font(Typeface.callout)
                        Spacer()
                        Image(systemName: "chevron.right")
                    }
                    .itemCard()
                }
                .buttonStyle(SoftPress())
                .padding(.leading, CGFloat(min(row.depth, 8)) * Space.s3)
            }
        } else if model.wikiFailures.contains(channel.room) || !model.channels(of: group).contains(channel) {
            retry
        } else {
            LoadingCard("Wiki", status: "Opening pages")
        }
    }
}

private struct WikiDetail: View {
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
            if let wiki = model.wikis[channel.room], let page = wiki.pages[id] {
                ModuleHeader("Page", backTitle: "Wiki", onBack: { dismiss() }) {
                    HeaderPill("Edit") { editing = true }
                    if model.ownRole(in: group)?.manages == true || page.author == model.ownUsername {
                        menu
                    }
                }
                if let problem { StateBanner(problem, systemImage: "exclamationmark.circle") }
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.s4) {
                        Text(page.title).font(Typeface.display)
                        ArticleMarkdown(page.body)
                    }
                    .itemCard()
                }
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
        .padding(Space.s4)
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
            ModuleHeader("Move", backTitle: "Page", onBack: { dismiss() }) {
                HeaderPill("Move", isProminent: true) {
                    move(WikiPost(kind: .movePage, id: page.id, parent: parent, order: order))
                }
            }
            Picker("Parent", selection: $parent) {
                Text("Top level").tag(UUID?.none)
                ForEach(wiki.tree.filter { $0.id != page.id }) { row in
                    Text(row.page.title).tag(Optional(row.id))
                }
            }
            .pickerStyle(.menu)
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
        .padding(Space.s4)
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
            ModuleHeader(page == nil ? "New page" : "Edit page", backTitle: "Wiki", onBack: { dismiss() }) { EmptyView() }
            if let editor = model.documentEditor, let wiki = model.wikis[channel.room],
               page == nil || page.flatMap({ wiki.pages[$0.id] }) != nil {
                TextField("Title", text: $title).font(Typeface.title).raisedField()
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
                .itemCard()
            } else {
                EmptyCard("Editor unavailable", systemImage: "exclamationmark.circle")
            }
        }
        .onAppear { title = page?.title ?? "" }
        .padding(Space.s4)
        .foregroundStyle(Theme.current.textPrimary.color)
        .background(Backdrop().ignoresSafeArea())
    }
}

import PhotosUI
import SwiftUI
import TotalityCore
import TotalityUI

/// The Public group switch in a group's settings. Nothing shows unless it would work.
struct GroupPublicSection: View {
    let model: GroupsModel
    let group: Group
    @State private var state: GroupPublicState?
    @State private var asking = false
    @State private var askingLink = false
    @State private var chosen: StoredCreatedInviteLink?
    @State private var picked: PhotosPickerItem?

    private var isOn: Bool { state?.listing != nil && state?.isWaitingToTurnOff != true }

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: 0) {
            if let state {
                VStack(alignment: .leading, spacing: Space.s3) {
                    SwitchRow("Public group", isOn: Binding(get: { isOn }, set: { on in
                        if on { asking = true } else { run { await model.turnOffPublic(group) } }
                    }))
                    .disabled(model.isWorking)
                    Text("Anyone on Totality can find the name, picture, description and number of members")
                        .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    if state.isWaitingToTurnOff {
                        Text("Still public. Totality will turn it off when you’re connected.")
                            .font(Typeface.caption).foregroundStyle(theme.danger.color)
                    }
                    if isOn, let listing = state.listing { details(listing) }
                }
                .itemCard()
            }
        }
        .task(id: group) { state = await model.publicState(of: group) }
        .confirmationDialog("Make \(group.name) public?", isPresented: $asking, titleVisibility: .visible) {
            Button("Make public") { run { await model.turnOnPublic(group) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The group’s name, picture, description and number of members aren’t encrypted. Anyone on Totality can see them.")
        }
        .confirmationDialog("Attach this link?", isPresented: $askingLink, titleVisibility: .visible) {
            Button("Attach link") {
                let choice = chosen
                run {
                    if let choice { await model.attachPublicLink(choice, of: group) } else { await model.makePublicLink(of: group) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The link isn’t encrypted. Anyone on Totality who finds the group can use it to join, and it shows who made it.")
        }
        .onChange(of: picked) {
            guard let item = picked else { return }
            picked = nil
            run {
                guard let data = try? await item.loadTransferable(type: Data.self) else {
                    model.notice = "That picture can’t be used."
                    return
                }
                await model.setPublicPicture(data, of: group)
            }
        }
    }

    @ViewBuilder private func details(_ listing: GroupListing) -> some View {
        RowLine()
        HStack(spacing: Space.s3) {
            if let picture = listing.picture { PublicGroupPicture(data: picture) }
            PhotosPicker(selection: $picked, matching: .images) {
                Text(listing.picture == nil ? "Choose picture" : "Change picture").font(Typeface.body)
            }
            Spacer(minLength: 0)
            if listing.picture != nil {
                HeaderPill("Remove") { run { await model.setPublicPicture(nil, of: group) } }
            }
        }
        RowLine()
        if listing.inviteLink == nil {
            Menu {
                ForEach(model.publicLinkChoices(of: group), id: \.id) { choice in
                    Button("Expires \(choice.expiresAt.formatted(date: .abbreviated, time: .shortened))") {
                        chosen = choice
                        askingLink = true
                    }
                }
                Button("Make a new link") {
                    chosen = nil
                    askingLink = true
                }
            } label: {
                Text("Attach invite link").font(Typeface.body).frame(maxWidth: .infinity, alignment: .leading)
            }
            .task { model.loadInviteLinks(for: group) }
        } else {
            HStack {
                Text("Invite link attached").font(Typeface.body)
                Spacer(minLength: Space.s2)
                HeaderPill("Remove") { run { await model.setPublicLink(nil, of: group) } }
            }
        }
    }

    private func run(_ change: @escaping @MainActor () async -> Void) {
        Task {
            await change()
            state = await model.publicState(of: group)
        }
    }
}

struct PublicGroupPicture: View {
    let data: Data?
    var side: CGFloat = Metric.headerButton

    var body: some View {
        if let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
           let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            Image(decorative: image, scale: 1).resizable().scaledToFill()
                .frame(width: side, height: side).clipShape(Circle())
        } else {
            Image(systemName: "person.3").frame(width: side, height: side).accessibilityHidden(true)
        }
    }
}

public struct PublicGroupsPresenter: ViewModifier {
    private let join: (URL) -> Void
    @State private var router = PublicGroupsRouter.shared

    public init(join: @escaping (URL) -> Void) {
        self.join = join
    }

    public func body(content: Content) -> some View {
        content.sheet(item: Binding(get: { router.shown }, set: { router.shown = $0 })) { shown in
            if let directory = router.directory {
                let joining: (URL) -> Void = { url in
                    router.shown = nil
                    Task {
                        try? await Task.sleep(for: .milliseconds(500))
                        join(url)
                    }
                }
                switch shown {
                case .search(let query):
                    PublicGroupSearchView(directory: directory, query: query, join: joining) { router.shown = nil }
                case .group(let card):
                    PublicGroupPage(directory: directory, card: card, join: joining) { router.shown = nil }
                }
            }
        }
    }
}

struct PublicGroupSearchView: View {
    let directory: any PublicGroupDirectory
    let query: String
    let join: (URL) -> Void
    let onClose: () -> Void
    @State private var found: [PublicGroupCard]?
    @State private var opened: PublicGroupCard?
    @State private var problem: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                if let problem {
                    StateBanner(problem, systemImage: "exclamationmark.circle")
                } else if let found {
                    if found.isEmpty {
                        EmptyCard("No public group matches “\(query)”", systemImage: "magnifyingglass")
                    } else {
                        GlassGroup {
                            ForEach(Array(found.enumerated()), id: \.element.id) { index, card in
                                if index > 0 { RowLine() }
                                Button { opened = card } label: {
                                    HStack(spacing: Space.s3) {
                                        PublicGroupPicture(data: card.picture)
                                        VStack(alignment: .leading) {
                                            Text(card.name).font(Typeface.body)
                                            if let members = card.members { Text(members).font(Typeface.caption) }
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(SoftPress())
                            }
                        }
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity).accessibilityLabel("Searching")
                }
            }
            .padding(Space.s4)
        }
        .sheetHeader("Public groups", onClose: onClose)
        .task(id: opened == nil) { if opened == nil { await search() } }
        .sheet(item: $opened) { card in
            PublicGroupPage(directory: directory, card: card, join: join) { opened = nil }
        }
    }

    private func search() async {
        do {
            found = try await directory.searchPublicGroups(query)
            problem = nil
        } catch GroupPageError.unavailable {
            found = []
        } catch {
            problem = GroupsModel.describePage(error)
        }
    }
}

/// The four things, Join when a link was attached, and Report and Block.
struct PublicGroupPage: View {
    let directory: any PublicGroupDirectory
    let card: PublicGroupCard
    let join: (URL) -> Void
    let onClose: () -> Void
    @State private var reporting = false
    @State private var blocking = false
    @State private var problem: String?

    var body: some View {
        ScrollView {
            VStack(spacing: Space.s4) {
                if let problem { StateBanner(problem, systemImage: "exclamationmark.circle") }
                VStack(spacing: Space.s2) {
                    PublicGroupPicture(data: card.picture, side: Metric.headerButton * 2)
                    Text(card.name).font(Typeface.title).multilineTextAlignment(.center)
                    if let members = card.members {
                        Text(members).font(Typeface.callout).foregroundStyle(Theme.current.textSecondary.color)
                    }
                    if !card.description.isEmpty {
                        Text(card.description).font(Typeface.body).multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity)
                .itemCard()
                if let link = card.inviteLink, InviteLink.parse(link) != nil {
                    HeaderPill("Join", isProminent: true, expands: true) { join(link) }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(Space.s4)
        }
        .sheetHeader("Public group", onClose: onClose) {
            HeaderMenu("More", systemImage: "ellipsis") {
                Button("Report") { reporting = true }
                Button("Block", role: .destructive) { blocking = true }
            }
        }
        .confirmationDialog("Block \(card.name)?", isPresented: $blocking, titleVisibility: .visible) {
            Button("Block", role: .destructive) { Task { if await block() { onClose() } } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You won’t find this group again.")
        }
        .sheet(isPresented: $reporting) {
            UnifiedReportSheet(
                target: .publicGroup(name: card.name),
                onReport: { reason in
                    (try? await directory.reportPublicGroup(card.id, reason: reason.sentence)) != nil
                },
                onBlock: { await block() },
                onClose: { reporting = false }
            )
        }
    }

    private func block() async -> Bool {
        do {
            try await directory.blockPublicGroup(card.id)
            return true
        } catch {
            problem = GroupsModel.describePage(error)
            return false
        }
    }
}

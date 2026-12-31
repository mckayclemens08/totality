import SwiftUI
import TotalityCore
import TotalityUI

/// A group's articles (approved mockup 2026-12-24). The owner turns them on and says which admins may publish. Admins
/// see what's published.
struct GroupArticlesView: View {
    let model: GroupsModel
    let group: Group
    @State private var turningOff = false
    @State private var takingDown: GroupPageArticle?
    @State private var isTurningOn = false
    @State private var showsPublishers = false
    @Environment(\.peopleFaces) private var faces
    @Environment(\.openURL) private var openURL

    /// Has to stay literally true (docs/group-articles-design.md).
    static let disclosure =
        "Totality’s server keeps the group’s name, who can publish, and the articles. These aren’t encrypted. Chats and docs stay encrypted."

    private var live: Group { model.group(group.room) ?? group }
    private var isOwner: Bool { model.ownRole(in: live) == .owner }
    private var state: GroupArticles { model.articlePages[group.room] ?? GroupArticles() }

    var body: some View {
        let state = self.state
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                if let notice = model.notice {
                    StateBanner(notice, systemImage: "exclamationmark.circle").onTapGesture { model.notice = nil }
                }
                switch state.phase {
                case .loading: loading
                case .failed(let detail):
                    ProblemCard("Couldn’t load articles", systemImage: "exclamationmark.triangle", detail: detail) {
                        HeaderPill("Try again", isProminent: true, expands: true) { Task { await reload() } }
                    }
                case .off:
                    if isOwner { ownerSwitch(isOn: false) } else { published(state) }
                case .on:
                    if let before = state.waitsFor {
                        StateBanner(before.isEmpty ? "Waiting for the owner before you" : "Waiting for \(firstName(before, faces))", systemImage: "clock",
                                    detail: "Articles are yours to change once their phone has opened Totality.")
                    }
                    published(state)
                    if state.waitsFor == nil, isOwner {
                        ownerSwitch(isOn: true)
                        whoCanPublish(state)
                    }
                }
            }
            .padding(Space.s4)
        }
        .background(Backdrop().ignoresSafeArea())
        .pushedHeader("Articles")
        .task { await model.loadArticles(in: live) }
        .refreshable { await reload() }
        .onAppear { model.appeared() }
        .onDisappear {
            model.disappeared()
            model.notice = nil
        }
        .confirmationDialog("Unpublish this article?", isPresented: Binding(
            get: { takingDown != nil }, set: { if !$0 { takingDown = nil } }
        ), titleVisibility: .visible, presenting: takingDown) { article in
            Button("Unpublish", role: .destructive) { Task { await model.takeDown(article, in: live) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("It’s taken down for everyone. Copies readers saved stay.")
        }
        .confirmationDialog("Stop publishing as \(live.name)?", isPresented: $turningOff, titleVisibility: .visible) {
            Button("Stop and take down", role: .destructive) { Task { await model.turnOffArticles(in: live) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(Self.consequence(of: state.published.count))
        }
    }

    static func consequence(of count: Int) -> String {
        let kept = "Copies readers saved stay. The drafts stay with whoever wrote them."
        return switch count {
        case 0: "No one can publish as this group until you turn it on again."
        case 1: "1 published article is taken down for everyone. \(kept)"
        default: "\(count) published articles are taken down for everyone. \(kept)"
        }
    }

    private func reload() async {
        model.notice = nil
        if state.phase != .on { model.articlePages[group.room] = GroupArticles() }
        await model.loadArticles(in: live)
    }

    // MARK: The owner's part

    @ViewBuilder
    private func ownerSwitch(isOn: Bool) -> some View {
        Toggle("Publish articles as \(live.name)", isOn: Binding(
            get: { isOn || isTurningOn },
            set: { wanted in
                if !wanted {
                    turningOff = true
                } else if !isOn {
                    isTurningOn = true
                    Task {
                        await model.turnOnArticles(in: live)
                        isTurningOn = false
                    }
                }
            }
        ))
        .font(Typeface.body)
        .toggleStyle(GlassToggleStyle())
        .disabled(model.isWorking)
        .itemCard()
        Text(Self.disclosure)
            .font(Typeface.caption)
            .foregroundStyle(Theme.current.textSecondary.color)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func whoCanPublish(_ state: GroupArticles) -> some View {
        let allowed = model.possiblePublishers(in: live).filter { state.publishers.contains($0.username.lowercased()) }.count
        VStack(spacing: Space.s4) {
            Button {
                withMotion(Motion.snappy) { showsPublishers.toggle() }
            } label: {
                HStack(spacing: Space.s2) {
                    Text("Who can publish as \(live.name)").font(Typeface.body).multilineTextAlignment(.leading)
                    Spacer(minLength: Space.s2)
                    Text(allowed == 0 ? "Only you" : "You and \(allowed)").font(Typeface.callout)
                        .foregroundStyle(Theme.current.textSecondary.color)
                    Image(systemName: "chevron.right").font(Typeface.caption)
                        .foregroundStyle(Theme.current.textSecondary.color)
                        .rotationEffect(.degrees(showsPublishers ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .frame(minHeight: Metric.headerButton)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(showsPublishers ? "Open" : "Closed")
            if showsPublishers { publishers(state) }
        }
        .itemCard()
    }

    @ViewBuilder
    private func publishers(_ state: GroupArticles) -> some View {
        if let owner = live.owner {
            person(owner, detail: "You · Owner") {
                Text("Always").font(Typeface.callout).foregroundStyle(Theme.current.textSecondary.color)
            }
            .accessibilityElement(children: .combine)
        }
        ForEach(model.possiblePublishers(in: live)) { member in
            person(member.username, detail: member.roleName) {
                Toggle("\(firstName(member.username, faces)) can publish", isOn: Binding(
                    get: { state.publishers.contains(member.username.lowercased()) },
                    set: { may in Task { await model.setMayPublish(member, may, in: live) } }
                ))
                .toggleStyle(GlassToggleStyle(showsLabel: false))
                .disabled(model.isWorking)
            }
        }
    }

    private func person(_ username: String, detail: String, @ViewBuilder trailing: () -> some View) -> some View {
        let theme = Theme.current
        return HStack(spacing: Space.s3) {
            MemberFace(username)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(faces?.shownName(of: username) ?? "@\(username)").font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                Text(detail).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
            Spacer(minLength: Space.s2)
            trailing()
        }
    }

    // MARK: What's published

    @ViewBuilder
    private func published(_ state: GroupArticles) -> some View {
        SectionLabel("Published")
        if state.published.isEmpty {
            EmptyCard("No articles yet", systemImage: "newspaper")
        } else {
            VStack(spacing: Space.s4) {
                ForEach(state.published) { article in row(article, mayTakeDown: state.mayTakeDown) }
            }
            .itemCard()
        }
    }

    private func row(_ article: GroupPageArticle, mayTakeDown: Bool) -> some View {
        let theme = Theme.current
        let title = article.details?.title ?? "An article you can’t see"
        return HStack(spacing: Space.s3) {
            TileIconSquare("newspaper", color: Theme.current.teal.color).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(title)
                    .font(Typeface.body)
                    .foregroundStyle((article.details == nil ? theme.textSecondary : theme.textPrimary).color)
                    .multilineTextAlignment(.leading)
                if let details = article.details {
                    Text("@\(details.handle) · \(details.publishedAt.formatted(.dateTime.month(.abbreviated).day()))")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: Space.s2)
            HeaderMenu("More for \(title)", systemImage: "ellipsis") {
                if let url = article.url {
                    Button("Open", systemImage: "eye") { openURL(url) }
                    Button("Copy link", systemImage: "link") { Clipboard.copy(url.absoluteString) }
                }
                if mayTakeDown {
                    Button("Unpublish", systemImage: "trash", role: .destructive) { takingDown = article }
                }
            }
        }
    }

    // MARK: Loading

    private var loading: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            PlaceholderRow(first: 0.70, second: 0.45).itemCard()
            VStack(spacing: Space.s4) {
                PlaceholderRow(first: 0.50, second: 0.35)
                PlaceholderRow(first: 0.60, second: 0.35)
                PlaceholderRow(first: 0.40, second: 0.35)
            }
            .itemCard()
            VStack(spacing: Space.s4) {
                PlaceholderRow(first: 0.75, second: 0.40)
                PlaceholderRow(first: 0.85, second: 0.40)
            }
            .itemCard()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Opening articles")
    }
}

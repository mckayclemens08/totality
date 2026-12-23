import SwiftUI
import TotalityCore
import TotalityUI

/// A result belongs only to the access check that loaded it.
struct SharedCardPresentation<Key: Equatable> {
    private var loaded: (key: Key, state: SharedCardState)?

    func visible(for key: Key) -> SharedCardState? {
        guard loaded?.key == key else { return nil }
        return loaded?.state
    }

    mutating func clear() { loaded = nil }

    mutating func show(_ state: SharedCardState, for key: Key, current: Key) {
        guard key == current else { return }
        loaded = (key, state)
    }

    /// Access can change while a card loads, and nothing need redraw the chat when it does. So an answer from
    /// before the change is thrown away and asked for again, rather than leaving the card loading for good.
    @MainActor
    static func settle(
        _ key: Key, current: @MainActor () -> Key, load: @MainActor () async -> SharedCardState
    ) async -> (key: Key, state: SharedCardState)? {
        var key = key
        for _ in 0..<5 {
            let state = await load()
            guard !Task.isCancelled else { return nil }
            let now = current()
            if now == key { return (key, state) }
            key = now
        }
        return (key, .failed)
    }
}

/// The message carries IDs. The owning module supplies the live preview under this person's current access.
struct SharedContentBubble: View {
    let shared: SharedContentLink.Shared
    let hooks: SharedContentHooks?
    @State private var presentation = SharedCardPresentation<LoadID>()
    @State private var attempt = 0
    @State private var opening: Task<Void, Never>?
    @Environment(\.scenePhase) private var scenePhase

    private struct LoadID: Equatable {
        let shared: SharedContentLink.Shared
        let attempt: Int
        let revision: [UUID]
        let active: Bool
    }

    private struct Look: Equatable {
        let access: LoadID
        let beat: UUID?
    }

    var body: some View {
        let theme = Theme.current
        let loadID = currentLoadID
        return Group {
            switch loadID.active ? presentation.visible(for: loadID) : nil {
            case nil:
                skeleton
            case .card(let content)?:
                Button { open(loadID) } label: { card(content) }
                    .disabled(opening != nil)
                    .buttonStyle(SoftPress())
                    .accessibilityHint("Opens the post")
            case .live(let content)?:
                if let link = shared.roomLink {
                    Button { open(loadID) } label: { liveCard(link, content) }
                        .buttonStyle(SoftPress())
                        .disabled(opening != nil)
                        .accessibilityHint("Opens the shared \(link.kind.noun)")
                }
            case .unavailable(let author)?:
                if let link = shared.roomLink {
                    placeholder(
                        systemImage: "lock", title: "You can’t open this \(link.kind.noun)",
                        detail: "Only members of the shared \(link.kind.noun) can see it, or sharing was stopped.",
                        button: nil
                    )
                } else {
                    placeholder(
                        systemImage: "lock", title: "You can't see this post",
                        detail: author.map { "It may be limited to @\($0)'s friends or approved followers, or it was deleted." }
                            ?? "It may be limited to its author's friends or approved followers, or it was deleted.",
                        button: author.map { name in ("View profile", { hooks?.openAuthor(name) }) }
                    )
                }
            case .failed?:
                placeholder(
                    systemImage: "exclamationmark.circle", title: "Couldn’t load this \(shared.roomLink?.kind.noun ?? "post")", detail: "Check your connection.",
                    button: ("Try again", { attempt += 1 })
                )
            }
        }
        .frame(maxWidth: Space.s8 * 4)
        .task(id: Look(access: loadID, beat: hooks?.beat())) {
            // Looking again under the same access keeps the card, and an opening one, as it is.
            let isShown = loadID.active && presentation.visible(for: loadID) != nil
            if !isShown {
                opening?.cancel()
                opening = nil
                presentation.clear()
            }
            guard loadID.active else { return }
            let settled = await SharedCardPresentation.settle(loadID, current: { currentLoadID }) {
                if let link = shared.roomLink {
                    await hooks?.resolveRoom(link) ?? .unavailable(author: nil)
                } else {
                    await hooks?.resolve(shared.ref, shared.author) ?? .unavailable(author: shared.author)
                }
            }
            guard let settled else { return }
            // A moment offline takes nothing away.
            if isShown, case .failed = settled.state { return }
            presentation.show(settled.state, for: settled.key, current: currentLoadID)
        }
        .onDisappear {
            opening?.cancel()
            opening = nil
            presentation.clear()
        }
        .foregroundStyle(theme.textPrimary.color)
    }

    private var currentLoadID: LoadID {
        LoadID(shared: shared, attempt: attempt, revision: hooks?.revision() ?? [], active: scenePhase == .active)
    }

    private func open(_ loadID: LoadID) {
        guard let hooks, opening == nil else { return }
        opening = Task {
            let failure: SharedCardState?
            if let link = shared.roomLink {
                failure = await hooks.openRoom(link)
            } else {
                failure = await hooks.open(shared.ref, shared.author)
            }
            guard !Task.isCancelled else { return }
            opening = nil
            if let failure { presentation.show(failure, for: loadID, current: currentLoadID) }
        }
    }

    private func liveCard(_ link: SharedRoomLink, _ content: SharedRoomCard) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s1) {
            Label(link.kind.cardLabel, systemImage: link.kind == .doc ? "doc.text" : "checklist")
                .font(Typeface.tileLabel)
                .tracking(Typeface.tileLabelTracking)
                .textCase(.uppercase)
                .foregroundStyle(theme.textSecondary.color)
            Text(content.title).font(Typeface.headline).lineLimit(2)
            if let excerpt = content.excerpt {
                Text(excerpt).font(Typeface.caption).lineLimit(2)
            }
            Text(content.status)
                .font(Typeface.micro)
                .foregroundStyle(theme.textSecondary.color)
        }
        .foregroundStyle(theme.textPrimary.color)
        .multilineTextAlignment(.leading)
        .padding(Space.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.card))
        .accessibilityElement(children: .combine)
    }

    private func card(_ content: SharedCardContent) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s2) {
            Label("Shared post", systemImage: "paperplane")
                .font(Typeface.tileLabel)
                .tracking(Typeface.tileLabelTracking)
                .textCase(.uppercase)
                .foregroundStyle(theme.textSecondary.color)
            HStack(spacing: Space.s2) {
                PersonFace(photo: nil, name: content.authorName, diameter: Space.s6)
                VStack(alignment: .leading, spacing: 0) {
                    Text(content.authorName).font(Typeface.caption.weight(.semibold)).foregroundStyle(theme.textPrimary.color).lineLimit(1)
                    Text("@\(content.author) · \(content.audience)").font(Typeface.micro).foregroundStyle(theme.textSecondary.color).lineLimit(1)
                }
            }
            if let data = content.thumbnail {
                OpenedImage(data: data)
                    .scaledToFill()
                    .frame(maxWidth: .infinity)
                    .frame(height: Metric.sharedPreview)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
                    .accessibilityHidden(true)
            }
            if !content.text.isEmpty {
                Text(content.text).font(Typeface.caption).foregroundStyle(theme.textPrimary.color).lineLimit(3)
                    .multilineTextAlignment(.leading)
            }
            HStack(spacing: Space.s3) {
                if let likes = content.likes { Label("\(likes)", systemImage: "heart") }
                Label("\(content.comments)", systemImage: "bubble.right")
            }
            .font(Typeface.micro)
            .foregroundStyle(theme.textSecondary.color)
        }
        .padding(Space.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func placeholder(systemImage: String, title: String, detail: String, button: (String, () -> Void)?) -> some View {
        let theme = Theme.current
        return VStack(spacing: Space.s2) {
            Image(systemName: systemImage)
                .font(Typeface.headline)
                .foregroundStyle(theme.textSecondary.color)
                .fixedIcon()
                .frame(width: Space.s7, height: Space.s7)
                .neumorphic(.raised, in: Circle())
                .accessibilityHidden(true)
            Text(title).font(Typeface.caption.weight(.semibold)).foregroundStyle(theme.textPrimary.color).multilineTextAlignment(.center)
            Text(detail).font(Typeface.micro).foregroundStyle(theme.textSecondary.color).multilineTextAlignment(.center)
            if let button {
                Button(button.0, action: button.1)
                    .font(Typeface.caption.weight(.bold))
                    .foregroundStyle(theme.accent.color)
                    .padding(.horizontal, Space.s3).padding(.vertical, Space.s2)
                    .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
                    .buttonStyle(SoftPress())
            }
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private var skeleton: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s2) {
            RoundedRectangle(cornerRadius: Radius.sm).fill(theme.textTertiary.color.opacity(0.25)).frame(width: Metric.choiceCell, height: Space.s2)
            if shared.roomLink == nil {
                RoundedRectangle(cornerRadius: Radius.sm).fill(theme.textTertiary.color.opacity(0.25)).frame(height: Metric.sharedPreview)
            }
            RoundedRectangle(cornerRadius: Radius.sm).fill(theme.textTertiary.color.opacity(0.25)).frame(height: Space.s2)
            RoundedRectangle(cornerRadius: Radius.sm).fill(theme.textTertiary.color.opacity(0.25)).frame(width: Metric.albumCell, height: Space.s2)
        }
        .padding(Space.s3)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel("Loading the shared \(shared.roomLink?.kind.noun ?? "post")")
    }
}

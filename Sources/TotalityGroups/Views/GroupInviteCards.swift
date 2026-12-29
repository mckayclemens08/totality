import SwiftUI
import TotalityCore
import TotalityUI

/// An invitation from a link that was just opened, until the person is in or lets it go.
@MainActor
@Observable
public final class OpenedInviteLink {
    enum Step: Equatable {
        case checking
        case ready(LookedUpInvitePreview)
        /// Join was pressed. An admin's phone lets them in, and it opens by itself.
        case joining(LookedUpInvitePreview)
        case failed(String)
    }

    private(set) var step: Step?
    private let model: GroupsModel
    private var turn = UUID()
    private var link = ""

    init(model: GroupsModel) { self.model = model }

    static let usedUp = "You’ve already used this invitation. Ask for a new link."

    /// `step`, unless the wait is over: they're in, maybe from another device, or an admin's phone turned them down.
    var shown: Step? {
        guard case .joining(let preview) = step else { return step }
        if model.group(preview.serverLink.groupRoomId) != nil { return nil }
        guard let request = model.pendingJoinRequests.first(where: { $0.linkId.lowercased() == preview.serverLink.id.lowercased() }),
              request.status == "cancelled" || request.status == "expired" else { return step }
        return .failed(Self.usedUp)
    }

    var groupRoom: String? {
        if case .joining(let preview) = step { preview.serverLink.groupRoomId } else { nil }
    }

    func open(_ link: String) async {
        self.link = link
        await check()
    }

    func check() async {
        let mine = UUID()
        turn = mine
        step = .checking
        do {
            let found = try await model.lookupInviteLink(from: link)
            guard turn == mine else { return }
            let room = found.serverLink.groupRoomId
            // Opened from outside, the app may not have listed its groups yet.
            if found.isUsedUp, model.group(room) == nil { await model.load() }
            guard turn == mine else { return }
            if model.group(room) != nil {
                close()
                model.groupToOpen = room
            } else if found.isUsedUp {
                step = .failed(Self.usedUp)
            } else {
                step = found.isAsked ? .joining(found) : .ready(found)
            }
        } catch {
            guard turn == mine else { return }
            step = .failed(GroupInviteServiceError.unusableCodeMessage)
        }
    }

    func join() async {
        guard case .ready(let preview) = step else { return }
        let mine = turn
        step = .joining(preview)
        do {
            try await model.askToJoin(preview)
        } catch {
            guard turn == mine else { return }
            step = .failed(GroupInviteServiceError.unusableCodeMessage)
        }
    }

    func close() {
        turn = UUID()
        step = nil
    }
}

/// Home's invitation cards: one from a link just opened, then the ones waiting for an answer (approved mockup,
/// 2026-12-25).
public struct GroupInviteCards: View {
    private let model: GroupsModel
    private let dismissed: Set<String>
    private let onDismiss: ((String) -> Void)?

    public init(model: GroupsModel, dismissed: Set<String> = [], onDismiss: ((String) -> Void)? = nil) {
        self.model = model
        self.dismissed = dismissed
        self.onDismiss = onDismiss
    }

    public static func visibleInvites(_ model: GroupsModel, dismissed: Set<String> = []) -> [SharedRoomInvite] {
        model.invites.filter { !dismissed.contains($0.room) }
    }

    public static func shows(_ model: GroupsModel, dismissed: Set<String> = []) -> Bool {
        !visibleInvites(model, dismissed: dismissed).isEmpty || model.openedLink?.shown != nil
    }

    /// Shows at most one actionable invitation at a time so Home's fixed notice slot never overflows
    /// over neighboring content (HOME-12 / HOME-13). Dismissing or resolving advances to the next.
    public var body: some View {
        if let opened = model.openedLink, let step = opened.shown, !isListed(opened) {
            card(opened, step)
        } else if let invite = Self.visibleInvites(model, dismissed: dismissed).first {
            GroupInviteCard(model: model, invite: invite, onDismiss: onDismiss.map { fn in { fn(invite.room) } })
        }
    }

    /// Once the invitation itself has arrived, its own card says where it stands.
    private func isListed(_ opened: OpenedInviteLink) -> Bool {
        model.invites.contains { $0.room == opened.groupRoom }
    }

    @ViewBuilder private func card(_ opened: OpenedInviteLink, _ step: OpenedInviteLink.Step) -> some View {
        switch step {
        case .checking:
            HStack(spacing: Space.s3) {
                ProgressView()
                Text("Opening your invitation")
                    .font(Typeface.callout)
                    .foregroundStyle(Theme.current.textPrimary.color)
            }
            .itemCard()
        case .ready(let preview):
            InviteCard(name: preview.serverLink.creatorHandle, icon: "person.2", iconColor: Theme.current.plum.color, title: "Join \(preview.preview.groupName)", detail: "@\(preview.serverLink.creatorHandle) invited you") {
                HeaderPill("Join", isProminent: true, expands: true) { Task { await opened.join() } }
                HeaderPill("Decline", expands: true) { opened.close() }
            }
        case .joining(let preview):
            InviteCard(name: preview.serverLink.creatorHandle, icon: "person.2", iconColor: Theme.current.plum.color, title: "Joining \(preview.preview.groupName)", detail: "It opens once an admin’s phone lets you in") {
                HeaderPill("Dismiss", expands: true) { opened.close() }
            }
        case .failed(let message):
            InviteCard(name: nil, icon: "exclamationmark.triangle", iconColor: Theme.current.clay.color, title: "That invitation didn’t open", detail: message) {
                HeaderPill("Try again", isProminent: true, expands: true) { Task { await opened.check() } }
                HeaderPill("Dismiss", expands: true) { opened.close() }
            }
        }
    }
}

/// Someone's face or group square, what they're asking, and the answers.
struct InviteCard<Answers: View>: View {
    let name: String?
    var icon: String? = nil
    var iconColor: Color? = nil
    let title: String
    let detail: String
    var onDismiss: (() -> Void)? = nil
    @ViewBuilder let answers: Answers

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: Space.s3) {
                if let icon, let iconColor {
                    TileIconSquare(icon, color: iconColor)
                } else if let name {
                    PersonFace(photo: nil, name: name, diameter: 40).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(Typeface.headline.weight(.semibold))
                        .foregroundStyle(theme.textPrimary.color)
                    Text(detail)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if let onDismiss {
                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(Typeface.caption.weight(.semibold))
                            .foregroundStyle(theme.textSecondary.color)
                            .touchTarget()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss invitation")
                }
            }
            .accessibilityElement(children: .contain)
            if Answers.self != EmptyView.self {
                HStack(spacing: Space.s2) { answers }
            }
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
    }
}

/// A group you've been invited to. Its name is encrypted, so until you join, only who asked shows, unless the
/// invitation came from a link.
struct GroupInviteCard: View {
    let model: GroupsModel
    let invite: SharedRoomInvite
    var onDismiss: (() -> Void)? = nil

    var body: some View {
        let link = model.verifiedLinkInvites[invite]
        let partial = model.pendingChannels.contains(invite)
        let verified = model.confirmedInvites.contains(invite)
        // An admin's phone adds a link joiner's channels after they join, so waiting isn't a failure.
        let waiting = model.waitsForAdmin(invite)
        let failed = partial || model.failedJoins.contains(invite) || !verified
        let isJoining = model.joining == invite
        #if DEBUG
        let sampleTitle: String? = invite.room == "!sample-book-club:totality.app" ? "Wasatch Book Club" : nil
        let sampleDetail: String? = invite.room == "!sample-book-club:totality.app" ? "Priya invited you" : nil
        #else
        let sampleTitle: String? = nil
        let sampleDetail: String? = nil
        #endif
        InviteCard(
            name: invite.inviter ?? link?.creatorHandle,
            icon: "person.2",
            iconColor: Theme.current.plum.color,
            title: sampleTitle ?? link.map { "\(isJoining || waiting ? "Joining" : "Join") \($0.groupName)" } ?? invite.inviter.map { "@\($0)" } ?? "A group",
            detail: sampleDetail ?? detail(link: link, partial: partial, verified: verified, waiting: waiting, isJoining: isJoining),
            onDismiss: isJoining ? nil : onDismiss
        ) {
            if isJoining {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: Metric.headerButton)
                    .accessibilityLabel("Joining")
            } else {
                HeaderPill(waiting ? "Check again" : failed ? "Try again" : "Join", isProminent: true, expands: true) {
                    Task {
                        if !verified, !partial { await model.load() } else { await model.join(invite, openImmediately: true) }
                    }
                }
                if !partial {
                    HeaderPill("Decline", expands: true) { Task { await model.decline(invite) } }
                }
            }
        }
        .contextMenu {
            if let onDismiss {
                Button("Dismiss", systemImage: "eye.slash", action: onDismiss)
            }
        }
        .swipeActions(edge: .trailing) {
            if let onDismiss {
                Button("Dismiss", action: onDismiss)
            }
        }
        .disabled(model.isWorking || model.joining != nil || model.refreshing)
    }

    private func detail(link: PersistedJoinRequest?, partial: Bool, verified: Bool, waiting: Bool, isJoining: Bool) -> String {
        if model.failedDecline == invite { return "Couldn’t decline this invitation" }
        if waiting { return "Its channels appear once an admin’s phone adds you" }
        if isJoining { return "Joining the group and its channels" }
        if partial { return "Couldn’t finish joining the group and its channels" }
        if model.failedJoins.contains(invite), verified { return "Couldn’t join this group" }
        if !verified { return "Couldn’t verify this invitation" }
        if let link { return "@\(invite.inviter ?? link.creatorHandle) invited you" }
        let role = model.inviteRoles[invite].map { " as \($0.name)" } ?? ""
        return "Invited you to a group\(role)"
    }
}

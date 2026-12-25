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
            let live = { (status: String?) in status.map { $0 != "cancelled" && $0 != "expired" } ?? false }
            // One that never reached the server is still theirs to send, as the same request.
            let sent = found.existingRequest?.status == "staged" ? nil : found.existingRequest?.status
            let asked = live(sent) || live(found.serverLink.myRequest?.status)
            step = asked ? .joining(found) : .ready(found)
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

    public init(model: GroupsModel) { self.model = model }

    public static func shows(_ model: GroupsModel) -> Bool {
        !model.invites.isEmpty || model.openedLink?.step != nil
    }

    public var body: some View {
        VStack(spacing: Space.s3) {
            if let opened = model.openedLink, let step = opened.step, !isListed(opened) { card(opened, step) }
            ForEach(model.invites) { GroupInviteCard(model: model, invite: $0) }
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
            InviteCard(name: preview.serverLink.creatorHandle, title: "Join \(preview.preview.groupName)", detail: "@\(preview.serverLink.creatorHandle) invited you") {
                HeaderPill("Join", isProminent: true, expands: true) { Task { await opened.join() } }
                HeaderPill("Decline", expands: true) { opened.close() }
            }
        case .joining(let preview):
            InviteCard(name: preview.serverLink.creatorHandle, title: "Joining \(preview.preview.groupName)", detail: "It opens once an admin’s phone lets you in") {}
        case .failed(let message):
            InviteCard(name: nil, title: "That invitation didn’t open", detail: message) {
                HeaderPill("Try again", isProminent: true, expands: true) { Task { await opened.check() } }
                HeaderPill("Dismiss", expands: true) { opened.close() }
            }
        }
    }
}

/// Someone's face, what they're asking, and the answers.
struct InviteCard<Answers: View>: View {
    let name: String?
    let title: String
    let detail: String
    @ViewBuilder let answers: Answers

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: Space.s3) {
                if let name { PersonFace(photo: nil, name: name, diameter: Metric.headerButton).accessibilityHidden(true) }
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(title)
                        .font(Typeface.headline)
                        .foregroundStyle(theme.textPrimary.color)
                    Text(detail)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            if Answers.self != EmptyView.self {
                HStack(spacing: Space.s2) { answers }
            }
        }
        .itemCard()
    }
}

/// A group you've been invited to. Its name is encrypted, so until you join, only who asked shows, unless the
/// invitation came from a link.
struct GroupInviteCard: View {
    let model: GroupsModel
    let invite: SharedRoomInvite

    var body: some View {
        let link = model.verifiedLinkInvites[invite]
        let partial = model.pendingChannels.contains(invite)
        let verified = model.confirmedInvites.contains(invite)
        // An admin's phone adds a link joiner's channels after they join, so waiting isn't a failure.
        let waiting = model.waitsForAdmin(invite)
        let failed = partial || model.failedJoins.contains(invite) || !verified
        let isJoining = model.joining == invite
        InviteCard(
            name: invite.inviter ?? link?.creatorHandle,
            title: link.map { "\(isJoining || waiting ? "Joining" : "Join") \($0.groupName)" } ?? invite.inviter.map { "@\($0)" } ?? "A group",
            detail: detail(link: link, partial: partial, verified: verified, waiting: waiting, isJoining: isJoining)
        ) {
            if isJoining {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: Metric.headerButton)
                    .accessibilityLabel("Joining")
            } else {
                HeaderPill(waiting ? "Check again" : failed ? "Try again" : "Join", isProminent: true, expands: true) {
                    Task {
                        if !verified, !partial { await model.load() } else { await model.join(invite) }
                    }
                }
                if !partial {
                    HeaderPill("Decline", expands: true) { Task { await model.decline(invite) } }
                }
            }
        }
        .disabled(model.isWorking || model.refreshing)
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

import SwiftUI
import TotalityUI

/// An invitation to one of Totality's groups, from the person this chat is with (approved mockup X71).
/// Groups keeps the invitation; the chat only shows it. Its name is encrypted until you join, unless it came
/// with a link that said it.
public struct ChatGroupInvite: Identifiable, Equatable, Sendable {
    public enum State: Sendable { case waiting, joining, unusable }
    public let id: String
    public let groupName: String?
    public let inviter: String
    public let role: String?
    /// When the seat held for you goes back to the group.
    public let seatEnds: Date?
    public let state: State

    public init(id: String, groupName: String?, inviter: String, role: String?, seatEnds: Date?, state: State) {
        self.id = id
        self.groupName = groupName
        self.inviter = inviter
        self.role = role
        self.seatEnds = seatEnds
        self.state = state
    }
}

/// What the app lends Messages from Groups, since neither imports the other.
@MainActor
public final class ChatGroupInvites {
    let from: (_ handle: String) -> [ChatGroupInvite]
    let decline: (_ id: String) async -> Void
    let review: () -> Void

    public init(from: @escaping (String) -> [ChatGroupInvite], decline: @escaping (String) async -> Void, review: @escaping () -> Void) {
        self.from = from
        self.decline = decline
        self.review = review
    }
}

extension EnvironmentValues {
    @Entry public var chatGroupInvites: ChatGroupInvites?
}

struct GroupInviteCard: View {
    let invite: ChatGroupInvite
    let hooks: ChatGroupInvites
    @State private var declining = false
    /// An invitation that can't be used, put away until the chat is opened again.
    @State private var dismissed = false

    var body: some View {
        let theme = Theme.current
        if !dismissed {
            VStack(alignment: .leading, spacing: Space.s3) {
                HStack(spacing: Space.s3) {
                    PersonFace(photo: nil, name: invite.groupName ?? "Group", diameter: Metric.headerButton)
                    VStack(alignment: .leading, spacing: Space.s1) {
                        Text(invite.groupName ?? "Group invitation").font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                        Text("Invited by @\(invite.inviter)" + (invite.role.map { " · \($0)" } ?? ""))
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
                if let ends = invite.seatEnds, invite.state != .unusable {
                    HStack(spacing: Space.s2) {
                        Text("Seat held")
                        Spacer(minLength: Space.s2)
                        Text("Expires \(ends.formatted(.dateTime.month(.abbreviated).day()))")
                    }
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityElement(children: .combine)
                }
                switch invite.state {
                case .unusable:
                    Label("This invitation can’t be used.", systemImage: "exclamationmark.triangle")
                        .labelStyle(.snug)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.danger.color)
                    HStack(spacing: Space.s2) {
                        HeaderPill("Dismiss", expands: true) { dismissed = true }
                        HeaderPill("Open Groups", isProminent: true, expands: true) { hooks.review() }
                    }
                case .joining:
                    HeaderPill("Joining…", isProminent: true, expands: true) {}.disabled(true)
                case .waiting:
                    HStack(spacing: Space.s2) {
                        HeaderPill(declining ? "Declining…" : "Decline", expands: true) {
                            Task {
                                declining = true
                                await hooks.decline(invite.id)
                                declining = false
                            }
                        }
                        HeaderPill("Review in Groups", isProminent: true, expands: true) { hooks.review() }
                    }
                    .disabled(declining)
                }
            }
            .itemCard()
            .padding(.vertical, Space.s2)
        }
    }
}

import SwiftUI
import TotalityCore
import TotalityUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Owner/admin screen for listing, creating, sharing, copying, and revoking Member invite links.
struct GroupInviteLinksView: View {
    private static let disclosure =
        "Totality's server sees which group this link is for, who made it, who asks to join, how it's used and its limits. The group name and inviter in the preview are encrypted."
    private static let revokeMessage =
        "No one new can ask to join with it. Invites already sent can still be accepted, and people already in the group stay."

    let model: GroupsModel
    let group: Group

    @State private var creating = false
    @State private var revoking: StoredCreatedInviteLink?
    @State private var copiedLinkId: String?
    @State private var errorMessage: String?

    var body: some View {
        let theme = Theme.current
        let links = model.activeInviteLinks[group.room] ?? []

        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                HStack(spacing: Space.s2) {
                    HeaderPill("New link", systemImage: "plus", isProminent: true) {
                        errorMessage = nil
                        creating = true
                    }
                    Spacer(minLength: 0)
                }

                if let errorMessage {
                    StateBanner(errorMessage, systemImage: "exclamationmark.circle")
                }

                if model.oldLinksEnded(in: group) {
                    StateBanner("Links made on this phone before the new owner have stopped working", systemImage: "link")
                }

                if links.isEmpty {
                    EmptyCard("No active invite links", systemImage: "link")
                } else {
                    ForEach(links) { link in
                        linkRow(link, theme: theme)
                    }
                }
            }
            .padding(Space.s4)
        }
        .background(Backdrop().ignoresSafeArea())
        .pushedHeader("Invite links")
        .onAppear {
            model.loadInviteLinks(for: group)
        }
        // Again when someone's added, which is when a link has been used.
        .task(id: model.group(group.room)?.members.count) { await model.refreshInviteLinks(for: group) }
        .refreshable { await model.refreshInviteLinks(for: group) }
        .sheet(isPresented: $creating) {
            NewInviteLinkSheet(
                model: model,
                group: group,
                disclosure: Self.disclosure
            ) {
                creating = false
            }
            .halfSheet()
        }
        .alert(
            "Revoke link?",
            isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }),
            presenting: revoking
        ) { link in
            Button("Revoke", role: .destructive) {
                Task { await performRevoke(link) }
            }
            Button("Cancel", role: .cancel) { revoking = nil }
        } message: { _ in
            Text(Self.revokeMessage)
        }
    }

    @ViewBuilder
    private func linkRow(_ link: StoredCreatedInviteLink, theme: Theme) -> some View {
        let originalString = link.hasEnded == true ? nil : model.originalInviteURL(for: link.id)
        let originalURL = originalString.flatMap(URL.init(string:))

        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                Text("Member")
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                Spacer(minLength: 0)
                Text(link.hasEnded == true ? "No longer works" : "\(link.usesCount) of \(link.maxUses) used")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }

            Text("Expires \(link.expiresAt.formatted(date: .abbreviated, time: .shortened))")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)

            HStack(spacing: Space.s2) {
                if let originalURL, let originalString {
                    SharePill(item: originalURL, isProminent: true)
                    HeaderPill(copiedLinkId == link.id ? "Copied" : "Copy") {
                        copiedLinkId = Clipboard.copy(originalString) ? link.id : nil
                    }
                } else {
                    HeaderPill("Copy") {}
                        .disabled(true)
                        .opacity(0.45)
                }

                Spacer(minLength: 0)

                HeaderPill("Revoke") {
                    revoking = link
                }
            }

            if originalURL == nil, link.hasEnded != true {
                Text("Only on the phone that made this link")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .itemCard()
    }

    private func performRevoke(_ link: StoredCreatedInviteLink) async {
        errorMessage = nil
        do {
            try await model.revokeInviteLink(link, in: group)
        } catch {
            errorMessage = GroupInviteServiceError.managing(error, otherwise: "Couldn't revoke this link. Try again.")
        }
    }
}

/// Sheet to choose TTL, use limit, and Member-only role for a new invite link.
struct NewInviteLinkSheet: View {
    let model: GroupsModel
    let group: Group
    let disclosure: String
    let onDone: () -> Void

    @State private var ttl: GroupInviteTTL = .day
    @State private var maxUses: GroupInviteMaxUses = .one
    @State private var busy = false
    @State private var errorMessage: String?

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    VStack(alignment: .leading, spacing: Space.s2) {
                        SectionLabel("Expires")
                        FilterPills(GroupInviteTTL.allCases, selection: $ttl, wraps: true, title: \.label)
                    }
                    .itemCard()

                    VStack(alignment: .leading, spacing: Space.s2) {
                        SectionLabel("Uses")
                        FilterPills(GroupInviteMaxUses.allCases, selection: $maxUses, wraps: true, title: \.label)
                    }
                    .itemCard()

                    HStack(spacing: Space.s2) {
                        Text("Role")
                            .font(Typeface.headline)
                            .foregroundStyle(theme.textPrimary.color)
                        Spacer(minLength: 0)
                        Text("Member")
                            .font(Typeface.body)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    .itemCard()

                    Text(disclosure)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)

                    if let errorMessage {
                        StateBanner(errorMessage, systemImage: "exclamationmark.circle")
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop().ignoresSafeArea())
            // Up here, so it isn't below the fold at half height.
            .sheetHeader("New invite link", close: "Cancel", isCloseDisabled: busy, onClose: onDone) {
                HeaderPill(busy ? "Creating…" : "Create", isProminent: true) { Task { await create() } }
                    .disabled(busy)
            }
        }
    }

    private func create() async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            _ = try await model.createInviteLink(for: group, ttl: ttl, maxUses: maxUses)
            onDone()
        } catch {
            errorMessage = GroupInviteServiceError.managing(error, otherwise: "Couldn't create this invite link. Try again.")
        }
    }
}

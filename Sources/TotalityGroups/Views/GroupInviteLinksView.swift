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
                HStack {
                    HeaderPill("New link", systemImage: "plus", isProminent: true) {
                        errorMessage = nil
                        creating = true
                    }
                    Spacer(minLength: 0)
                }

                if let errorMessage {
                    StateBanner(errorMessage, systemImage: "exclamationmark.circle")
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
        .navigationTitle("Invite links")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear {
            model.loadInviteLinks(for: group)
        }
        .sheet(isPresented: $creating) {
            NewInviteLinkSheet(
                model: model,
                group: group,
                disclosure: Self.disclosure
            ) {
                creating = false
            }
            .presentationDetents([.medium, .large])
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
        let originalString = model.originalInviteURL(for: link.id)
        let originalURL = originalString.flatMap(URL.init(string:))

        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(alignment: .firstTextBaseline) {
                Text("Member")
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                Spacer(minLength: 0)
                Text("\(link.usesCount) of \(link.maxUses) used")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }

            Text("Expires \(link.expiresAt.formatted(date: .abbreviated, time: .shortened))")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)

            HStack(spacing: Space.s2) {
                if let originalURL, let originalString {
                    ShareLink(item: originalURL) {
                        Label("Share", systemImage: "square.and.arrow.up")
                            .font(Typeface.callout)
                            .foregroundStyle(theme.accentOn.color)
                            .padding(.horizontal, Space.s4)
                            .padding(.vertical, Space.s2)
                            .background(Capsule().fill(theme.accent.color))
                    }
                    .buttonStyle(SoftPress())

                    HeaderPill(copiedLinkId == link.id ? "Copied" : "Copy") {
                        copy(originalString)
                        copiedLinkId = link.id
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

            if originalURL == nil {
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
            errorMessage = (error as? LocalizedError)?.errorDescription ?? GroupInviteServiceError.unusableCodeMessage
        }
    }

    private func copy(_ value: String) {
        #if os(iOS)
        UIPasteboard.general.string = value
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        #endif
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
                        Text("Expires")
                            .font(Typeface.headline)
                            .foregroundStyle(theme.textPrimary.color)
                        FilterPills(GroupInviteTTL.allCases, selection: $ttl, title: \.label)
                    }
                    .itemCard()

                    VStack(alignment: .leading, spacing: Space.s2) {
                        Text("Uses")
                            .font(Typeface.headline)
                            .foregroundStyle(theme.textPrimary.color)
                        FilterPills(GroupInviteMaxUses.allCases, selection: $maxUses, title: \.label)
                    }
                    .itemCard()

                    HStack {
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

                    HeaderPill(busy ? "Creating…" : "Create link", isProminent: true) {
                        Task { await create() }
                    }
                    .disabled(busy)
                }
                .padding(Space.s4)
            }
            .background(Backdrop().ignoresSafeArea())
            .navigationTitle("New invite link")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onDone)
                        .disabled(busy)
                }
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
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't create this invite link. Try again."
        }
    }
}

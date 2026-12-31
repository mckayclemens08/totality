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
    private static let revokeMessage =
        "No one new can ask to join with it. Invites already sent can still be accepted, and people already in the group stay."

    let model: GroupsModel
    let group: Group

    @State private var creating = false
    @State private var sharing: StoredCreatedInviteLink?
    @State private var revoking: StoredCreatedInviteLink?
    @State private var copiedLinkId: String?
    @State private var errorMessage: String?

    var body: some View {
        let theme = Theme.current
        let manages = model.group(group.room).flatMap { model.ownRole(in: $0) }?.manages == true
        let links = manages ? model.activeInviteLinks[group.room] ?? [] : []

        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                HStack(spacing: Space.s2) {
                    if manages {
                        HeaderPill("New link", systemImage: "plus", isProminent: true) {
                            errorMessage = nil
                            creating = true
                        }
                    } else {
                        Text("Ask an admin first").font(Typeface.body).foregroundStyle(theme.textSecondary.color)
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
        #if os(iOS)
        .sheet(item: $sharing) { link in
            if let raw = model.originalInviteURL(for: link.id), let url = URL(string: raw) {
                SystemShareSheet(items: [url], onDone: { sharing = nil })
            } else {
                EmptyCard("This link can’t be shared", systemImage: "lock")
            }
        }
        #endif
        .sheet(isPresented: $creating) {
            NewInviteLinkSheet(model: model, group: group) {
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

    /// "3 of 10 used · ends Jan 1".
    static func use(of link: StoredCreatedInviteLink) -> String {
        guard link.hasEnded != true else { return "No longer works" }
        return "\(link.usesCount) of \(link.maxUses) used · ends \(link.expiresAt.formatted(.dateTime.month(.abbreviated).day()))"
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
                if let originalURL {
                    #if os(iOS)
                    HeaderPill("Share", systemImage: "square.and.arrow.up", isProminent: true) {
                        Task {
                            guard let value = await model.copyableURL(for: link), URL(string: value) == originalURL else {
                                errorMessage = "This link can’t be shared."
                                return
                            }
                            sharing = link
                        }
                    }
                    #else
                    SharePill(item: originalURL, isProminent: true)
                    #endif
                    HeaderPill(copiedLinkId == link.id ? "Copied" : "Copy") {
                        Task {
                            guard let value = await model.copyableURL(for: link) else {
                                copiedLinkId = nil
                                errorMessage = "This link can’t be copied."
                                return
                            }
                            copiedLinkId = Clipboard.copy(value) ? link.id : nil
                        }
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

/// How long a new link lasts and how many times it works. Everyone who uses one joins as a Member.
struct NewInviteLinkSheet: View {
    private static let disclosure =
        "Totality's server sees which group this link is for, who made it, who asks to join, how it's used and its limits. The group name and inviter in the preview are encrypted."

    let model: GroupsModel
    let group: Group
    let onDone: () -> Void

    @State private var ttl: GroupInviteTTL = .week
    @State private var maxUses: GroupInviteMaxUses = .five
    @State private var busy = false
    @State private var errorMessage: String?

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    VStack(spacing: Space.s3) {
                        row("Joins as", "Member")
                        RowLine()
                        Menu {
                            Picker("Ends", selection: $ttl) {
                                ForEach(GroupInviteTTL.allCases) { Text($0.label).tag($0) }
                            }
                        } label: { row("Ends", "In \(ttl.label)") }
                        RowLine()
                        Menu {
                            Picker("Can be used", selection: $maxUses) {
                                ForEach(GroupInviteMaxUses.allCases) { Text($0.label).tag($0) }
                            }
                        } label: { row("Can be used", maxUses == .one ? "Once" : "\(maxUses.label) times") }
                    }
                    .itemCard()

                    Text(Self.disclosure)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)

                    if let errorMessage {
                        StateBanner(errorMessage, systemImage: "exclamationmark.circle")
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop().ignoresSafeArea())
            .safeAreaInset(edge: .bottom) {
                HeaderPill(busy ? "Making…" : "Make link", isProminent: true, expands: true) { Task { await create() } }
                    .disabled(busy)
                    .padding(Space.s4)
            }
            .sheetHeader("New link", close: "Cancel", isCloseDisabled: busy, onClose: onDone)
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(spacing: Space.s2) {
            Text(title).font(Typeface.tileRow.weight(.medium)).foregroundStyle(Theme.current.textPrimary.color)
            Spacer(minLength: 0)
            Text(value).font(Typeface.callout).foregroundStyle(Theme.current.textSecondary.color)
        }
        .frame(minHeight: Space.s7)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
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

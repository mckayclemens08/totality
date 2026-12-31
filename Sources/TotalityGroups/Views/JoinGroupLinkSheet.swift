import SwiftUI
import TotalityUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Applicant sheet for pasting or opening an invite link, seeing which group it opens, and asking to join.
struct JoinGroupLinkSheet: View {
    private static let requestedMessage =
        "Request sent. Once an admin's phone sends your invite, it appears here and in Messages."

    let model: GroupsModel
    let initialInput: String?
    let onDone: () -> Void

    @State private var linkText: String
    @State private var lookingUp = false
    @State private var asking = false
    @State private var preview: LookedUpInvitePreview?
    @State private var sentRequest: PersistedJoinRequest?
    @State private var failureMessage: String?

    init(model: GroupsModel, initialInput: String? = nil, onDone: @escaping () -> Void) {
        self.model = model
        self.initialInput = initialInput
        self.onDone = onDone
        _linkText = State(initialValue: initialInput ?? "")
    }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    HStack(spacing: Space.s2) {
                        Image(systemName: "link").foregroundStyle(theme.textSecondary.color).accessibilityHidden(true)
                        TextField("", text: $linkText, prompt: placeholder("Paste the link"))
                            .font(Typeface.body)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .onSubmit { Task { await reviewLink() } }
                        Button("Paste") {
                            if let pasted = readClipboard() {
                                if pasted == linkText { Task { await reviewLink() } }
                                else { linkText = pasted }
                            }
                        }
                        .font(Typeface.callout.weight(.semibold))
                        .foregroundStyle(theme.textPrimary.color)
                        .buttonStyle(TextPress())
                        .touchTarget()
                    }
                    .raisedField()
                    .disabled(asking || lookingUp)

                    if let failureMessage {
                        StateBanner(failureMessage, systemImage: "exclamationmark.circle")
                    }

                    if let sentRequest {
                        sentCard(groupName: sentRequest.groupName, creatorHandle: sentRequest.creatorHandle, theme: theme)
                    } else if let preview {
                        if preview.isAsked {
                            sentCard(groupName: preview.preview.groupName, creatorHandle: preview.serverLink.creatorHandle, theme: theme)
                        } else {
                            reviewCard(preview, theme: theme)
                        }
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop().ignoresSafeArea())
            .safeAreaInset(edge: .bottom) { bottomButton }
            .sheetHeader("Join with a link", close: "Done", isCloseDisabled: lookingUp || asking, onClose: onDone)
            .onChange(of: linkText) {
                preview = nil
                sentRequest = nil
                failureMessage = nil
                if InviteLink.parse(linkText) != nil { Task { await reviewLink() } }
            }
            .task {
                if let initialInput, !initialInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    await reviewLink()
                }
            }
        }
        .interactiveDismissDisabled(asking)
        .groupSheet(.join, expanded: failureMessage != nil || sentRequest != nil || preview?.isAsked == true)
    }

    /// Looks the link up first, then asks to join.
    @ViewBuilder private var bottomButton: some View {
        if sentRequest == nil, preview?.isAsked != true, failureMessage != OpenedInviteLink.usedUp {
            HeaderPill(asking ? "Joining…" : lookingUp ? "Checking…" : "Join", isProminent: true, expands: true) {
                Task {
                    if let preview { await sendRequest(preview) } else { await reviewLink() }
                }
            }
            .disabled(asking || lookingUp || linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .padding(Space.s4)
        }
    }

    private func reviewCard(_ preview: LookedUpInvitePreview, theme: Theme) -> some View {
        HStack(spacing: Space.s3) {
            TileIconSquare("person.3", color: theme.teal.color)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(preview.preview.groupName).font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                Text("Link from @\(preview.serverLink.creatorHandle)")
                    .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
            Spacer(minLength: 0)
        }
        .itemCard()
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func sentCard(groupName: String, creatorHandle: String, theme: Theme) -> some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            Text(groupName)
                .font(Typeface.title)
                .foregroundStyle(theme.textPrimary.color)

            Text("Link from @\(creatorHandle)")
                .font(Typeface.callout)
                .foregroundStyle(theme.textSecondary.color)

            StateBanner(Self.requestedMessage, systemImage: "checkmark.circle")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .itemCard()
    }

    private func reviewLink() async {
        guard !lookingUp, !asking else { return }
        let input = linkText
        lookingUp = true
        failureMessage = nil
        sentRequest = nil
        preview = nil
        defer { lookingUp = false }
        do {
            let checked = try await model.lookupInviteLink(from: input)
            guard input == linkText else { return }
            if checked.isUsedUp { failureMessage = OpenedInviteLink.usedUp }
            else { preview = checked }
        } catch {
            preview = nil
            failureMessage = GroupInviteServiceError.unusableCodeMessage
        }
    }

    private func sendRequest(_ preview: LookedUpInvitePreview) async {
        guard !asking, !lookingUp, sentRequest == nil, self.preview == preview,
              InviteLink.parse(linkText) == preview.parsedLink, !preview.isUsedUp, !preview.isAsked else { return }
        asking = true
        failureMessage = nil
        defer { asking = false }
        do {
            sentRequest = try await model.askToJoin(preview)
        } catch {
            self.preview = nil
            failureMessage = GroupInviteServiceError.unusableCodeMessage
        }
    }

    private func readClipboard() -> String? {
        Clipboard.pasteText()
    }
}

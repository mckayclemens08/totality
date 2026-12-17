import SwiftUI
import TotalityUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Applicant sheet for pasting or opening an invite link, reviewing its decrypted preview, and asking to join.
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
                    VStack(alignment: .leading, spacing: Space.s3) {
                        TextField("", text: $linkText, prompt: placeholder("Paste invite link"))
                            .font(Typeface.body)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .raisedField()

                        HStack(spacing: Space.s2) {
                            HeaderPill("Paste") {
                                if let pasted = readClipboard() {
                                    linkText = pasted
                                    Task { await reviewLink() }
                                }
                            }
                            HeaderPill(lookingUp ? "Checking…" : "Review invite", isProminent: preview == nil) {
                                Task { await reviewLink() }
                            }
                            .disabled(lookingUp || asking || linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    .itemCard()

                    if let failureMessage {
                        StateBanner(failureMessage, systemImage: "exclamationmark.circle")
                    }

                    if let sentRequest {
                        sentCard(groupName: sentRequest.groupName, creatorHandle: sentRequest.creatorHandle, theme: theme)
                    } else if let preview {
                        if let existing = preview.existingRequest,
                           existing.status != "cancelled", existing.status != "expired" {
                            sentCard(groupName: preview.preview.groupName, creatorHandle: preview.serverLink.creatorHandle, theme: theme)
                        } else if let remote = preview.serverLink.myRequest,
                                  remote.status != "cancelled", remote.status != "expired" {
                            sentCard(groupName: preview.preview.groupName, creatorHandle: preview.serverLink.creatorHandle, theme: theme)
                        } else {
                            reviewCard(preview, theme: theme)
                        }
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop().ignoresSafeArea())
            .navigationTitle("Join with a link")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", action: onDone)
                        .disabled(lookingUp || asking)
                }
            }
            .task {
                if let initialInput, !initialInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    await reviewLink()
                }
            }
        }
    }

    @ViewBuilder
    private func reviewCard(_ preview: LookedUpInvitePreview, theme: Theme) -> some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            Text(preview.preview.groupName)
                .font(Typeface.title)
                .foregroundStyle(theme.textPrimary.color)

            Text("Link from @\(preview.serverLink.creatorHandle)")
                .font(Typeface.callout)
                .foregroundStyle(theme.textSecondary.color)

            HeaderPill(asking ? "Sending…" : "Ask to join", isProminent: true) {
                Task { await sendRequest(preview) }
            }
            .disabled(asking || lookingUp)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .itemCard()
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
        lookingUp = true
        failureMessage = nil
        sentRequest = nil
        preview = nil
        defer { lookingUp = false }
        do {
            preview = try await model.lookupInviteLink(from: linkText)
        } catch {
            preview = nil
            failureMessage = GroupInviteServiceError.unusableCodeMessage
        }
    }

    private func sendRequest(_ preview: LookedUpInvitePreview) async {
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
        #if os(iOS)
        return UIPasteboard.general.string
        #elseif os(macOS)
        return NSPasteboard.general.string(forType: .string)
        #else
        return nil
        #endif
    }
}

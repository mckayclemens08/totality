import SwiftUI
import TotalityCore
import TotalityUI

/// In-app two-step account deletion (GAP-05 / D5, approved mockup).
/// Blocks deletion until every owned group is handed over and the exact username is typed.
/// States plainly what goes after 7 days, when backups let go, and what stays on other phones.
struct DeleteAccountView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let model: AccountModel
    let username: String
    @State private var typedUsername = ""
    @State private var confirming = false
    @State private var checkingGroups = false

    private var blockers: [OwnedGroupBlocker] {
        model.ownedGroups?() ?? []
    }

    private var canSubmit: Bool {
        model.ownedGroups?()?.isEmpty == true
            && AccountDeletionStatus.usernameMatches(typedUsername, expected: username)
            && !model.isWorking
    }

    var body: some View {
        let theme = Theme.current
        ScrollView {
            VStack(alignment: .leading, spacing: Metric.tileGap) {
                if let status = model.deletionStatus {
                    scheduledCard(status)
                    if let notice = model.notice { ProblemText(notice) }
                } else {
                    Text("After \(AccountDeletionStatus.gracePeriodDays) days, we delete your messages, files, mail, posts and address from our servers. Until then, return here and tap Cancel deletion to keep your account.")
                        .font(Typeface.body)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(AccountDeletionStatus.backupRetentionNote)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)

                    if model.ownedGroups?() == nil {
                        GlassGroup {
                            ProblemText("Waiting for Groups to check which groups you own. If you’re offline, reconnect and try again.")
                                .padding(.top, Space.s2)
                            if let check = model.onCheckOwnedGroups {
                                HeaderPill(checkingGroups ? "Checking…" : "Try again", isProminent: true) {
                                    checkingGroups = true
                                    Task {
                                        await check()
                                        checkingGroups = false
                                    }
                                }
                                .disabled(checkingGroups)
                                .padding(.bottom, Space.s2)
                            }
                        }
                    } else if !blockers.isEmpty {
                        GlassGroup {
                            SectionLabel("Hand over groups you own first")
                                .padding(.top, Space.s2)
                            ForEach(blockers) { group in
                                HStack(spacing: Space.s3) {
                                    Image(systemName: "person.3")
                                        .font(Typeface.body)
                                        .foregroundStyle(theme.plum.color)
                                        .accessibilityHidden(true)
                                    Text("\(group.name) needs a new owner")
                                        .font(Typeface.body)
                                        .foregroundStyle(theme.textPrimary.color)
                                    Spacer(minLength: Space.s2)
                                    if let onOpenGroup = model.onOpenGroup {
                                        HeaderPill("Hand over") { onOpenGroup(group.id) }
                                    }
                                }
                                .padding(.vertical, Space.s2)
                            }
                        }
                    }

                    GlassGroup {
                        HStack(spacing: Space.s3) {
                            Image(systemName: "bubble.left")
                                .font(Typeface.body)
                                .foregroundStyle(theme.blue.color)
                                .accessibilityHidden(true)
                            Text(AccountDeletionStatus.othersCopyNote)
                                .font(Typeface.body)
                                .foregroundStyle(theme.textPrimary.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, Space.s2)

                        if let onExport = model.onExportData {
                            Button(action: onExport) {
                                HStack(spacing: Space.s3) {
                                    Image(systemName: "square.and.arrow.down")
                                        .font(Typeface.body)
                                        .foregroundStyle(theme.teal.color)
                                        .accessibilityHidden(true)
                                    Text("Save a copy first")
                                        .font(Typeface.body)
                                        .foregroundStyle(theme.textPrimary.color)
                                    Spacer(minLength: 0)
                                    Chevron()
                                }
                                .padding(.vertical, Space.s2)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    GlassGroup {
                        SectionLabel("Removed after \(AccountDeletionStatus.gracePeriodDays) days")
                            .padding(.top, Space.s2)
                        Text(AccountDeletionStep.allCases.map(\.label).formatted(.list(type: .and)) + ".")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.bottom, Space.s2)
                    }

                    VStack(alignment: .leading, spacing: Space.s2) {
                        SectionLabel("Type your username")
                        TextField(username, text: $typedUsername, prompt: placeholder(username))
                            .font(Typeface.body)
                            .foregroundStyle(theme.textPrimary.color)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .raisedField()
                    }

                    if let notice = model.notice {
                        ProblemText(notice)
                    }

                    if dynamicTypeSize.isAccessibilitySize {
                        deleteSubmitButton
                            .padding(.top, Space.s2)
                    }
                }
            }
            .padding(Space.s4)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            if model.deletionStatus == nil, !dynamicTypeSize.isAccessibilitySize {
                deleteSubmitButton
                    .padding(Space.s4)
            }
        }
        .background(Backdrop())
        .pushedHeader("Delete account")
        .confirmationDialog(
            "Delete @\(username) in \(AccountDeletionStatus.gracePeriodDays) days?",
            isPresented: $confirming,
            titleVisibility: .visible
        ) {
            Button("Delete in \(AccountDeletionStatus.gracePeriodDays) days", role: .destructive) {
                let typed = typedUsername
                Task { await model.requestAccountDeletion(typedUsername: typed) }
            }
            Button("Keep account", role: .cancel) {}
        } message: {
            Text("\(AccountDeletionStatus.othersCopyNote) \(AccountDeletionStatus.backupRetentionNote)")
        }
    }

    private var deleteSubmitButton: some View {
        HeaderPill(
            model.isWorking ? "Scheduling…" : "Delete in \(AccountDeletionStatus.gracePeriodDays) days",
            expands: true,
            isDestructive: true
        ) {
            confirming = true
        }
        .disabled(!canSubmit)
    }

    private func scheduledCard(_ status: AccountDeletionStatus) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s4) {
            StepCard(
                "Scheduled for deletion",
                detail: "Deletion starts \(status.scheduledFor.formatted(date: .long, time: .shortened)). Tap Cancel deletion before then to keep your account.",
                systemImage: "trash",
                tint: theme.danger.color
            ) {
                HeaderPill(
                    model.isWorking ? "Cancelling…" : "Cancel deletion",
                    isProminent: true,
                    expands: true
                ) {
                    Task { await model.cancelAccountDeletion() }
                }
                .disabled(model.isWorking || !status.canCancel(at: Date()))
            }
            Text(AccountDeletionStatus.backupRetentionNote)
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
            if !status.completedSteps.isEmpty || !status.pendingSteps.isEmpty {
                GlassGroup {
                    SectionLabel("Steps")
                        .padding(.top, Space.s2)
                    ForEach(AccountDeletionStep.allCases, id: \.self) { step in
                        let done = status.completedSteps.contains(step)
                        HStack {
                            Text(step.label)
                                .font(Typeface.callout)
                                .foregroundStyle(theme.textPrimary.color)
                            Spacer(minLength: 0)
                            Text(done ? "Done" : "Pending")
                                .font(Typeface.caption)
                                .foregroundStyle(done ? theme.success.color : theme.textSecondary.color)
                        }
                        .padding(.vertical, Space.s1)
                    }
                }
            }
        }
    }
}

import SwiftUI
import TotalityUI

/// The one card Messages shows when its history backup can't be opened (owner, 2026-12-05: it "needs
/// to be intuitive"). Tapping anywhere on it, or Fix, opens `BackupFixSheet`.
struct BackupPausedCard: View {
    let onFix: () -> Void

    var body: some View {
        let theme = Theme.current
        Button(action: onFix) {
            HStack(spacing: Space.s3) {
                Image(systemName: "exclamationmark.shield")
                    .font(Typeface.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedIcon()
                    .frame(width: Space.s6, height: Space.s6)
                    .background(theme.textPrimary.color.opacity(Glass.chip), in: Circle())
                VStack(alignment: .leading, spacing: Space.s1 / 2) {
                    Text("Backup is paused")
                        .font(Typeface.tileRow.weight(.medium))
                        .foregroundStyle(theme.textPrimary.color)
                    Text("New messages aren’t being saved for a new phone.")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Space.s2)
                Text("Fix")
                    .font(Typeface.callout.weight(.semibold))
                    .foregroundStyle(theme.accentOn.color)
                    .padding(.horizontal, Space.s4)
                    .padding(.vertical, Space.s2)
                    .background(theme.accent.color, in: Capsule())
            }
            .padding(Space.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Backup is paused. New messages aren’t being saved for a new phone.")
        .accessibilityHint("Opens how to fix it")
        .accessibilityAddTraits(.isButton)
    }
}

/// What Start new backup keeps and what it gives up, said before anything happens, then one button.
/// No key is shown or typed: the phone already has the secret.
struct BackupFixSheet: View {
    let model: MessagesModel
    let onClose: () -> Void

    @State private var working = false
    @State private var done = false

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s4) {
            if done { finished } else { explanation }
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s6)
        .padding(.bottom, Space.s4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Backdrop())
        .foregroundStyle(theme.textPrimary.color)
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(working)
        .onAppear { model.backupProblem = nil }
    }

    @ViewBuilder private var explanation: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s1) {
            Text("Start a new backup")
                .font(Typeface.screenTitle)
                .accessibilityAddTraits(.isHeader)
            Text("Your old backup can’t be opened from this phone, so Totality can’t add to it.")
                .font(Typeface.callout)
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        PageScroll {
            VStack(spacing: Space.s3) {
                group("Stays the same") {
                    point("checkmark", "Everything on this phone", "All your chats and messages stay right here.")
                    point("checkmark", "From now on", "New messages are backed up again, so a new phone gets them.")
                }
                group("What you give up") {
                    point("xmark", "Messages before today on a new phone", "The old backup is removed. If you switch phones, earlier messages won’t come with you.")
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        if let problem = model.backupProblem {
            Text(problem)
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
        }
        VStack(spacing: Space.s2) {
            HeaderPill(working ? "Starting…" : model.backupProblem == nil ? "Start new backup" : "Try again", isProminent: true, expands: true) {
                start()
            }
            .disabled(working)
            Button(action: onClose) {
                Text("Not now")
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textSecondary.color)
                    .frame(maxWidth: .infinity, minHeight: Metric.headerButton)
                    .contentShape(Rectangle())
            }
            .buttonStyle(SoftPress())
            .disabled(working)
        }
    }

    @ViewBuilder private var finished: some View {
        let theme = Theme.current
        Spacer(minLength: 0)
        Image(systemName: "checkmark")
            .font(Typeface.title.weight(.semibold))
            .fixedIcon()
            .frame(width: Space.s8, height: Space.s8)
            .neumorphic(.raised, in: Circle())
            .frame(maxWidth: .infinity)
        Text("You’re backed up")
            .font(Typeface.screenTitle)
            .frame(maxWidth: .infinity)
            .accessibilityAddTraits(.isHeader)
        Text("New messages are saved from now on. Messages’ menu shows History backed up.")
            .font(Typeface.callout)
            .foregroundStyle(theme.textSecondary.color)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
        Spacer(minLength: 0)
        HeaderPill("Done", isProminent: true, expands: true, action: onClose)
    }

    private func start() {
        working = true
        model.backupProblem = nil
        Task {
            let ok = await model.startNewBackup()
            working = false
            if ok { withMotion(Motion.snappy) { done = true } }
            else if model.backupProblem == nil { onClose() }
        }
    }

    private func group(_ title: String, @ViewBuilder _ rows: () -> some View) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s1) {
            Text(title)
                .font(Typeface.tileLabel)
                .tracking(Typeface.tileLabelTracking)
                .textCase(.uppercase)
                .foregroundStyle(theme.textSecondary.color)
                .padding(.top, Space.s2)
            rows()
        }
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
    }

    private func point(_ icon: String, _ title: String, _ detail: String) -> some View {
        let theme = Theme.current
        return HStack(alignment: .top, spacing: Space.s3) {
            Image(systemName: icon)
                .font(Typeface.caption.weight(.semibold))
                .fixedIcon()
                .frame(width: Space.s6, height: Space.s6)
                .background(theme.textPrimary.color.opacity(Glass.chip), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s1 / 2) {
                Text(title).font(Typeface.tileRow.weight(.medium))
                Text(detail)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, Space.s2)
        .accessibilityElement(children: .combine)
    }
}

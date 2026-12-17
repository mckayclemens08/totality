import SwiftUI
import TotalityCore

/// "Offline · 3 waiting to send", with View outbox. Shows only when something is waiting or the
/// connection is gone (app-wide screen 13).
public struct OutboxBanner: View {
    let outbox: Outbox
    let onOpen: () -> Void

    public init(outbox: Outbox = .shared, onOpen: @escaping () -> Void) {
        self.outbox = outbox
        self.onOpen = onOpen
    }

    public static func shows(_ outbox: Outbox = .shared) -> Bool {
        outbox.isOffline || !outbox.items.isEmpty
    }

    public var body: some View {
        let theme = Theme.current
        let items = outbox.items
        let waiting = outbox.waitingCount
        let review = items.count - waiting
        Button(action: onOpen) {
            HStack(spacing: Space.s3) {
                Image(systemName: outbox.isOffline ? "wifi.slash" : "tray.and.arrow.up")
                    .font(Typeface.callout)
                    .accessibilityHidden(true)
                Text(Self.line(offline: outbox.isOffline, waiting: waiting, review: review))
                    .font(Typeface.callout)
                    .lineLimit(1)
                Spacer(minLength: Space.s2)
                Text("View outbox")
                    .font(Typeface.callout)
                    .foregroundStyle(theme.accent.color)
            }
            .foregroundStyle(theme.textPrimary.color)
            .padding(.horizontal, Space.s4)
            .padding(.vertical, Space.s3)
            .itemCard()
        }
        .buttonStyle(.plain)
    }

    static func line(offline: Bool, waiting: Int, review: Int) -> String {
        var parts: [String] = offline ? ["Offline"] : []
        if waiting > 0 { parts.append("\(waiting) waiting to send") }
        if review > 0 { parts.append(review == 1 ? "1 to review" : "\(review) to review") }
        return parts.isEmpty ? "Outbox" : parts.joined(separator: " · ")
    }
}

/// Everything waiting to send, across all apps: Retry, Cancel (kept as a draft), and Review for an
/// offline edit with two versions (app-wide screens 13–15).
public struct OutboxView: View {
    let outbox: Outbox
    let onClose: () -> Void
    @State private var cancelling: OutboxItem?
    @State private var busy: Set<String> = []

    public init(outbox: Outbox = .shared, onClose: @escaping () -> Void) {
        self.outbox = outbox
        self.onClose = onClose
    }

    public var body: some View {
        let theme = Theme.current
        let items = outbox.items
        VStack(spacing: Space.s3) {
            ModuleHeader("Outbox", backTitle: "Close", onBack: onClose) { EmptyView() }
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    Text("Across all apps")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                    if outbox.isOffline {
                        StateBanner(items.isEmpty ? "Offline" : "Offline · \(outbox.waitingCount) waiting to send", systemImage: "wifi.slash")
                    }
                    if items.isEmpty {
                        EmptyCard("All caught up", systemImage: "checkmark.circle", detail: "Nothing is waiting to send.")
                    } else {
                        ForEach(items) { item in row(item) }
                    }
                }
            }
            .scrollClipDisabled()
        }
        .padding(Space.s4)
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .background(Backdrop().ignoresSafeArea())
        .confirmationDialog(
            "Cancel this message?", isPresented: Binding(get: { cancelling != nil }, set: { if !$0 { cancelling = nil } }),
            titleVisibility: .visible, presenting: cancelling
        ) { item in
            Button("Cancel message", role: .destructive) {
                cancelling = nil
                run(item) { await outbox.cancel(item) }
            }
            Button("Keep queued", role: .cancel) { cancelling = nil }
        } message: { item in
            Text(Self.cancelLine(item))
        }
    }

    private func row(_ item: OutboxItem) -> some View {
        let theme = Theme.current
        let working = busy.contains(item.id)
        return HStack(spacing: Space.s3) {
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(item.title)
                    .font(Typeface.body)
                    .lineLimit(2)
                Text(item.detail + " · " + Self.stateName(item.state))
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            Spacer(minLength: Space.s2)
            if working {
                ProgressView().accessibilityLabel("Working")
            } else if item.state == .needsReview {
                HeaderPill("Review") { outbox.review(item) }
            } else if !item.canRetry, !item.canCancel {
                HeaderPill("Open") { outbox.review(item) }
            } else {
                if item.canRetry, item.state == .failed {
                    HeaderPill("Retry") { run(item) { await outbox.retry(item) } }
                }
                if item.canCancel {
                    HeaderPill("Cancel") { cancelling = item }
                }
            }
        }
        .itemCard()
    }

    static func cancelLine(_ item: OutboxItem) -> String {
        let who = item.place.isEmpty ? "No one" : "No one in \(item.place)"
        return item.keepsDraft ? "\(who) will see it. Its words go back to the chat’s draft." : "\(who) will see it."
    }

    static func stateName(_ state: OutboxItem.State) -> String {
        switch state {
        case .waiting: "Waiting"
        case .failed: "Didn’t send"
        case .needsReview: "Needs review"
        }
    }

    private func run(_ item: OutboxItem, _ work: @escaping () async -> Void) {
        busy.insert(item.id)
        Task {
            await work()
            busy.remove(item.id)
        }
    }
}

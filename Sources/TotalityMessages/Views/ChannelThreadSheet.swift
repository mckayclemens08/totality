import SwiftUI
import TotalityCore
import TotalityUI

struct ThreadDestination: Identifiable {
    let root: String?
    var event: String? = nil
    var id: String { root ?? "all" }
}

struct ThreadLabel: View {
    let activity: ThreadActivity
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        SideBySide(alignment: .center, spacing: Space.s1) {
            Label(activity.label, systemImage: "bubble.left.and.bubble.right")
            if let latest = activity.latest {
                if !typeSize.isAccessibilitySize { Text("·") }
                if Calendar.current.isDateInToday(latest) {
                    Text(latest, style: .time)
                } else {
                    Text(latest, format: .dateTime.month().day().hour().minute())
                }
            }
        }
        .font(Typeface.caption)
        .foregroundStyle(Theme.current.textSecondary.color)
    }
}

struct ChannelThreadSheet: View {
    let channel: ChatModel
    let messages: MessagesModel
    let onOpenAccount: (() -> Void)?
    let initialRoot: String?
    var searchEvent: String? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var page: ChannelThreadPage?
    @State private var loading = false
    @State private var closed = false
    @State private var selection: String?
    @State private var focused: ChatModel?
    @State private var failed = false
    @State private var attempt = 0

    private var root: String? { selection ?? initialRoot }

    var body: some View {
        ZStack {
            if let focused {
                ChatView(model: focused, messages: messages, onOpenAccount: onOpenAccount, searchEvent: searchEvent, onGone: {
                    messages.onManualNavigation?()
                    dismiss()
                })
            } else {
                VStack(spacing: Space.s4) {
                    ModuleHeader(root == nil ? "Threads" : "Thread", backTitle: "Close", onBack: {
                        messages.onManualNavigation?()
                        dismiss()
                    })
                    if failed {
                        Banner(text: root == nil ? "Couldn’t load threads." : "Couldn’t open thread.")
                        HeaderPill("Try again") { attempt += 1 }
                    } else if let page, root == nil, channel.loaded {
                        rows(channel.threads(in: page.roots))
                        if page.more != nil {
                            if loading {
                                ProgressView()
                            } else {
                                HeaderPill("Load more") { attempt += 1 }
                            }
                        }
                    } else {
                        ProgressView(root == nil ? "Finding threads…" : "Opening thread…")
                    }
                    Spacer()
                }
                .headerPageInsets()
                .foregroundStyle(Theme.current.textPrimary.color)
            }
        }
        .background(Backdrop().ignoresSafeArea())
        .task(id: attempt) {
            guard !closed else { return }
            failed = false
            loading = true
            defer { loading = false }
            do {
                if let root {
                    let model = try await channel.openThread(root)
                    guard !closed, !Task.isCancelled else { model.close(); return }
                    focused = model
                } else {
                    let next: ChannelThreadPage
                    if let more = page?.more {
                        next = try await more()
                    } else {
                        next = try await channel.loadThreads()
                    }
                    guard !closed, !Task.isCancelled else { return }
                    page = ChannelThreadPage(roots: (page?.roots ?? []) + next.roots, more: next.more)
                }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        .onDisappear {
            closed = true
            focused?.close()
        }
    }

    @ViewBuilder private func rows(_ threads: [ChatMessage]) -> some View {
        if threads.isEmpty && page?.more == nil {
            EmptyCard("No threads yet", systemImage: "bubble.left.and.bubble.right")
        } else {
            PageScroll {
                LazyVStack(spacing: Space.s3) {
                    ForEach(threads) { message in
                        GlassGroup {
                            Button {
                                selection = message.matrixEventID
                                attempt += 1
                            } label: {
                                HStack(spacing: Space.s2) {
                                    VStack(alignment: .leading, spacing: Space.s1) {
                                        Text(MentionText.plain(message.body)).font(Typeface.tileRow).lineLimit(2)
                                        Text(messages.people.name(ofMatrixID: message.sender)).font(Typeface.caption)
                                        if let activity = message.threadActivity { ThreadLabel(activity: activity) }
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                }
                                .multilineTextAlignment(.leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }
}

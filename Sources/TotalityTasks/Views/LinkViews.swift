import SwiftUI
import TotalityCore
import TotalityUI

extension ModuleID {
    /// How a task's link names where it came from.
    var sourceName: String {
        switch self {
        case .mail: "Mail"
        case .messages: "Messages"
        case .photos: "Photos"
        case .reader: "Reader"
        case .web: "Web"
        case .calendar: "Calendar"
        default: rawValue.capitalized
        }
    }

    var sourceImage: String {
        switch self {
        case .mail: "envelope"
        case .messages: "bubble.left"
        case .photos: "photo"
        case .reader: "book"
        case .web: "globe"
        case .calendar: "calendar"
        default: "link"
        }
    }
}

/// "From": the quote, if there is one, and the link back to where the task came from (step 4 board, task
/// detail). A source that's gone says so, with Remove, and the task keeps its title (decision 6).
struct SourceCard: View {
    let model: TasksModel
    let task: TaskItem
    let source: TaskSource
    private var availability: TaskSourceAvailability { model.sourceAvailability?(source) ?? .unavailable }
    private var isGone: Bool { availability == .missing }

    var body: some View {
        let theme = Theme.current
        return GlassGroup {
            VStack(alignment: .leading, spacing: Space.s3) {
                SectionLabel("From")
                if let quote = source.quote, !isGone {
                    Text("“\(quote)”")
                        .font(Typeface.callout.weight(.regular))
                        .italic()
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(6)
                        .accessibilityLabel("Quote: \(quote)")
                }
                HStack(spacing: Space.s3) {
                    Image(systemName: source.module.sourceImage)
                        .font(Typeface.callout)
                        .foregroundStyle(isGone ? theme.textSecondary.color : theme.accent.color)
                        .fixedIcon()
                        .frame(width: Space.s6)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: Space.s1 / 2) {
                        Text(sourceLabel)
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .lineLimit(1)
                        Text(isGone ? "The task keeps its title" : source.title)
                            .font(Typeface.callout)
                            .foregroundStyle(theme.textPrimary.color)
                            .lineLimit(2)
                    }
                    Spacer(minLength: Space.s2)
                    if isGone {
                        HeaderPill("Remove") { Task { await model.removeSource(of: task.id) } }
                            .accessibilityLabel("Remove the link")
                    } else {
                        HeaderPill("Open") { Task { await model.openSource(of: task) } }
                            .accessibilityLabel("Open in \(source.module.sourceName)")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, Space.s1)
            .padding(.bottom, Space.s2)
            .opacity(isGone ? 0.75 : 1)
            .contentShape(Rectangle())
            .contextMenu {
                Button("Remove link", systemImage: "link.badge.minus", role: .destructive) {
                    Task { await model.removeSource(of: task.id) }
                }
            }
        }
    }

    private var sourceLabel: String {
        if source.module == .calendar, availability != .available {
            return isGone ? "This event was deleted." : "Event availability hasn’t been confirmed."
        }
        return switch availability {
        case .available: label
        case .unavailable: "\(source.module.sourceName) link availability hasn’t been confirmed"
        case .missing: "\(source.module.sourceName) item no longer available"
        }
    }

    private var label: String {
        [source.module.sourceName, source.detail].compactMap { $0 }.joined(separator: " · ")
    }
}

/// The Waiting list: tasks waiting for a reply, which tick themselves off when one comes (decision 1).
struct WaitingScreen: View {
    @Bindable var model: TasksModel
    let onBack: () -> Void
    @Binding var openTask: UUID?

    var body: some View {
        let list = model.waitingList
        VStack(spacing: 0) {
            ModuleHeader("Waiting", backTitle: "Back", onBack: onBack)
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s2)
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    if list.open.isEmpty, list.doneToday.isEmpty {
                        EmptyCard("Nothing is waiting", systemImage: "hourglass")
                    }
                    ForEach(list.open) { task in row(task) }
                    if !list.doneToday.isEmpty {
                        SectionLabel("Done today")
                            .padding(.top, list.open.isEmpty ? 0 : Space.s3)
                        ForEach(list.doneToday) { task in row(task).opacity(0.6) }
                    }
                }
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s4)
                .padding(.bottom, Space.s8)
            }
            .topScrollFade()
        }
        .background(Backdrop())
        .edgeSwipeBack(onBack)
    }

    private func row(_ task: TaskItem) -> some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            TaskRow(
                model: model, task: task, bucket: .anytime, onTap: { openTask = task.id }
            )
            if let line = model.waitingLine(for: task) {
                Label(line, systemImage: task.isCompleted ? "checkmark" : "hourglass")
                    .font(Typeface.caption)
                    .foregroundStyle(Theme.current.textSecondary.color)
                    .padding(.leading, Space.s4)
            }
        }
    }
}

/// "Linked": messages, documents and tasks connected to this task, each opening where it lives. One that
/// was removed or lost says so, with Remove link (app-wide screen 12).
struct LinkedCard: View {
    let model: TasksModel
    let task: TaskItem
    @Binding var adding: Bool

    var body: some View {
        Group {
            if !task.links.isEmpty { card }
        }
        .sheet(isPresented: $adding) { searchSheet }
    }

    private var card: some View {
        let theme = Theme.current
        return GlassGroup {
            VStack(alignment: .leading, spacing: Space.s3) {
                SectionLabel("Linked")
                ForEach(task.links, id: \.self) { link in row(link) }
                if model.linkSearch != nil, task.links.count < TaskItem.linkLimit {
                    HeaderPill("Add link", systemImage: "plus") { adding = true }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, Space.s1)
            .padding(.bottom, Space.s2)
        }
    }

    @ViewBuilder private var searchSheet: some View {
            if let search = model.linkSearch?() {
                SearchView(
                    search: search,
                    isHitVisible: { hit in model.canLink(hit, to: task) && (model.linkHitVisible?(hit) ?? true) },
                    onOpen: { hit in
                        adding = false
                        Task { await model.addLink(hit, to: task.id) }
                    },
                    onClose: { adding = false }
                )
            } else {
                EmptyCard("Search isn't ready", systemImage: "link", detail: "Try again in a moment.") {
                    HeaderPill("Close") { adding = false }
                }
                .padding(Space.s4)
            }
    }

    private func row(_ link: TaskSource) -> some View {
        let theme = Theme.current
        let gone = model.linkAvailability(link) == .missing
        return HStack(spacing: Space.s3) {
            Image(systemName: link.module.sourceImage)
                .font(Typeface.callout)
                .foregroundStyle(gone ? theme.textSecondary.color : theme.accent.color)
                .fixedIcon()
                .frame(width: Space.s6)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s1 / 2) {
                Text(gone ? "Item unavailable" : link.title)
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(2)
                Text(gone ? "It was removed or you lost access. You can remove the link from this task."
                          : [link.module.sourceName, link.detail].compactMap { $0 }.joined(separator: " · "))
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(gone ? 3 : 1)
            }
            Spacer(minLength: Space.s2)
            if gone {
                HeaderPill("Remove link") { Task { await model.removeLink(link, from: task.id) } }
            } else {
                HeaderPill("Open") { Task { await model.openLink(link) } }
                    .accessibilityLabel("Open \(link.title) in \(link.module.sourceName)")
            }
        }
        .contextMenu {
            Button("Remove link", systemImage: "link.badge.minus", role: .destructive) {
                Task { await model.removeLink(link, from: task.id) }
            }
        }
    }
}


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
        return VStack(alignment: .leading, spacing: Space.s2) {
            Text("From")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: Space.s3) {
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
                        Button("Remove") { Task { await model.removeSource(of: task.id) } }
                            .font(Typeface.callout)
                            .foregroundStyle(theme.textSecondary.color)
                            .accessibilityLabel("Remove the link")
                    } else {
                        Button("Open") { Task { await model.openSource(of: task) } }
                            .font(Typeface.callout)
                            .foregroundStyle(theme.accent.color)
                            .accessibilityLabel("Open in \(source.module.sourceName)")
                    }
                }
            }
            .padding(Space.s3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
            .opacity(isGone ? 0.75 : 1)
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
        let theme = Theme.current
        let list = model.waitingList
        VStack(spacing: 0) {
            HStack(spacing: Space.s3) {
                HeaderButton("Back", systemImage: "chevron.left", action: onBack)
                Spacer(minLength: 0)
            }
            .frame(minHeight: Metric.headerButton)
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s2)
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    ScreenTitle("Waiting", subtitle: "Ticks itself off when someone replies")
                    if list.open.isEmpty, list.doneToday.isEmpty {
                        Text("Nothing is waiting. In Mail, choose Add as waiting for reply on a message you sent.")
                            .font(Typeface.callout.weight(.regular))
                            .foregroundStyle(theme.textSecondary.color)
                            .padding(.top, Space.s4)
                    }
                    ForEach(list.open) { task in row(task) }
                    if !list.doneToday.isEmpty {
                        Text("Done today")
                            .font(Typeface.callout)
                            .foregroundStyle(theme.textSecondary.color)
                            .padding(.top, Space.s3)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(list.doneToday) { task in row(task).opacity(0.6) }
                    }
                }
                .padding(.horizontal, Space.s4)
                .padding(.bottom, Space.s8)
            }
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
    @State private var adding = false

    var body: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s2) {
            Text("Linked")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: Space.s3) {
                if task.links.isEmpty {
                    VStack(alignment: .leading, spacing: Space.s1) {
                        Text("No linked items").font(Typeface.callout).foregroundStyle(theme.textPrimary.color)
                        Text("Connect a message, document or task.").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    }
                } else {
                    ForEach(task.links, id: \.self) { link in row(link) }
                }
                if model.linkSearch != nil, task.links.count < TaskItem.linkLimit {
                    HeaderPill("Add link", systemImage: "plus") { adding = true }
                }
            }
            .padding(Space.s3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        }
        .sheet(isPresented: $adding) {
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
    }

    private func row(_ link: TaskSource) -> some View {
        let theme = Theme.current
        let gone = model.linkAvailability(link) == .missing
        return HStack(spacing: Space.s3) {
            Image(systemName: link.module.sourceImage)
                .font(Typeface.callout)
                .foregroundStyle(gone ? theme.textSecondary.color : theme.accent.color)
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
                Button("Remove link") { Task { await model.removeLink(link, from: task.id) } }
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textSecondary.color)
            } else {
                Button("Open") { Task { await model.openLink(link) } }
                    .font(Typeface.callout)
                    .foregroundStyle(theme.accent.color)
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

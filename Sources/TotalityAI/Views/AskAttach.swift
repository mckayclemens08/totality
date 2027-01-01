import SwiftUI
import TotalityCore
import TotalityUI

/// The composer's plus: the app's Add sheet, with what Ask can be handed.
struct AskAttach: ViewModifier {
    let model: AIModel
    @Binding var isPresented: Bool
    @Binding var attached: [AskAttachment]
    @State private var choosingFiles = false
    @State private var picking: AskPickModule?

    func body(content: Content) -> some View {
        content
            .photoChooser(isPresented: $isPresented, limit: AskAttachment.most, sources: [
                AttachRow(.files) { choosingFiles = true },
                AttachRow("Reader", systemImage: "book", tint: .pine, opensPage: true) { picking = .init(id: .reader) },
                AttachRow("Calendar", systemImage: "calendar", tint: .gold, opensPage: true) { picking = .init(id: .calendar) },
                AttachRow("Tasks", systemImage: "checklist", tint: .teal, opensPage: true) { picking = .init(id: .tasks) },
            ]) { media in
                for one in media {
                    switch one {
                    case .photo(let data, _): add(await AskAttachment.photo(data))
                    case .video(let url):
                        try? FileManager.default.removeItem(at: url)
                        add(.unreadable(.photos, "Video", "Ask can’t read videos."))
                    }
                }
            }
            .picksFiles(isPresented: $choosingFiles, multiple: true) { urls in
                Task { for url in urls.prefix(AskAttachment.most) { add(await AskAttachment.file(url)) } }
            }
            .sheet(item: $picking) { module in
                AskPickSheet(model: model, module: module.id) { item in
                    picking = nil
                    Task { add(await model.attachment(for: item)) }
                } onClose: { picking = nil }
            }
    }

    private func add(_ one: AskAttachment) {
        guard attached.count < AskAttachment.most else {
            model.notice = "A question can take up to \(AskAttachment.most) things."
            return
        }
        attached.append(one)
        AccessibilityNotification.Announcement(one.problem ?? "Attached \(one.title)").post()
    }
}

struct AskPickModule: Identifiable { let id: ModuleID }

/// One thing from Reader, Calendar or Tasks.
private struct AskPickSheet: View {
    let model: AIModel
    let module: ModuleID
    let onPick: (AIContextItem) -> Void
    let onClose: () -> Void
    @State private var items: [AIContextItem]?
    @State private var failed = false
    @State private var attempt = 0

    private var name: String { module == .reader ? "Reader" : module == .calendar ? "Calendar" : "Tasks" }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Metric.tileGap) {
                    if failed {
                        EmptyCard("Couldn’t open \(name)", systemImage: "exclamationmark.triangle") {
                            HeaderPill("Try again", isProminent: true) { attempt += 1 }
                        }
                    } else if let items {
                        if items.isEmpty {
                            EmptyCard("Nothing in \(name)", systemImage: AIHomeView.mark(module).icon) { EmptyView() }
                        } else {
                            GlassGroup {
                                LazyVStack(spacing: 0) {
                                    ForEach(items) { item in
                                        if item.id != items.first?.id { Divider() }
                                        AskRow(module: module, title: item.title,
                                               detail: item.date?.formatted(date: .abbreviated, time: .omitted)) { onPick(item) }
                                            .padding(.vertical, Space.s2)
                                    }
                                }
                            }
                        }
                    } else {
                        LoadingCard(name, status: "Loading")
                    }
                }
                .padding(Space.s4)
            }
            .sheetHeader(name, onClose: onClose)
        }
        .task(id: attempt) {
            failed = false
            items = await model.attachable(module)
            failed = items == nil
        }
    }
}

/// What's going with the next question, each with a way to take it out.
struct AskChips: View {
    @Binding var attached: [AskAttachment]

    var body: some View {
        let theme = Theme.current
        AskFlow {
            ForEach(attached) { one in
                HStack(spacing: Space.s2) {
                    VStack(alignment: .leading, spacing: Space.hairline) {
                        Label(one.title, systemImage: AIHomeView.mark(one.module).icon)
                            .font(Typeface.callout)
                            .foregroundStyle(theme.textPrimary.color)
                        if let note = one.problem ?? (one.cut ? "Only the start is read" : nil) {
                            Text(note)
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                    Button { attached.removeAll { $0.id == one.id } } label: {
                        Image(systemName: "xmark")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .touchTarget()
                    }
                    .buttonStyle(SoftPress())
                    .accessibilityLabel("Take out \(one.title)")
                }
                .padding(.leading, Space.s3)
                .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

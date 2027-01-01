import SwiftUI

/// "Deleted “Buy stove fuel” · Undo · 5s": the one bar for anything that can still be taken back (approved
/// mockup F14). With `until`, it counts down to when it can't.
public struct UndoBar: View {
    let text: String
    let until: Date?
    let onUndo: () -> Void
    let onDismiss: (() -> Void)?

    public init(_ text: String, until: Date? = nil, onUndo: @escaping () -> Void, onDismiss: (() -> Void)? = nil) {
        self.text = text
        self.until = until
        self.onUndo = onUndo
        self.onDismiss = onDismiss
    }

    static func secondsLeft(until: Date, now: Date) -> Int { max(1, Int(until.timeIntervalSince(now).rounded(.up))) }

    public var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s3) {
            Text(text)
                .font(Typeface.callout)
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { onDismiss?() }
            Button(action: onUndo) {
                Group {
                    if let until {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text("Undo · \(Self.secondsLeft(until: until, now: context.date))s").monospacedDigit()
                        }
                    } else {
                        Text("Undo")
                    }
                }
                .font(Typeface.callout.weight(.semibold))
                .foregroundStyle(theme.accent.color)
                .fixedSize()
                .touchTarget()
            }
            .buttonStyle(SoftPress())
            .accessibilityLabel("Undo")
        }
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s3)
        // Frosted, so a row under it blurs instead of showing through its words.
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        // VoiceOver hears what was done as it happens, and that it can be taken back.
        .task(id: text) { AccessibilityNotification.Announcement("\(text). Undo available.").post() }
    }
}

extension View {
    /// Asks before something is gone for good. The words say what goes and from where; the app never deletes
    /// anything permanently without this.
    public func confirmsPermanentDelete(
        _ title: String, detail: String? = nil, button: String = "Delete", isPresented: Binding<Bool>, delete: @escaping () -> Void
    ) -> some View {
        sheet(isPresented: isPresented) {
            PermanentDeleteSheet(title: title, detail: detail, button: button) { delete() }
        }
    }

    /// The same, for one item out of many.
    public func confirmsPermanentDelete<Item>(
        _ item: Binding<Item?>, title: @escaping (Item) -> String, detail: @escaping (Item) -> String? = { _ in nil },
        button: String = "Delete", delete: @escaping (Item) -> Void
    ) -> some View {
        sheet(item: Binding(get: { item.wrappedValue.map(Doomed.init) }, set: { if $0 == nil { item.wrappedValue = nil } })) { chosen in
            PermanentDeleteSheet(title: title(chosen.item), detail: detail(chosen.item), button: button) { delete(chosen.item) }
        }
    }
}

/// Lets the sheet keep the words for its item while it slides away.
private struct Doomed<Item>: Identifiable {
    let item: Item
    var id: Int { 0 }
}

struct PermanentDeleteSheet: View {
    let title: String
    let detail: String?
    let button: String
    let delete: () -> Void
    @State private var height: CGFloat = 0
    @State private var confirmed = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let theme = Theme.current
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                Text(title)
                    .font(Typeface.title)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Label(detail ?? "This can’t be undone.", systemImage: "exclamationmark.triangle")
                    .labelStyle(.snug)
                    .font(Typeface.callout.weight(.regular))
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Space.s3) {
                    HeaderPill("Cancel", expands: true) { dismiss() }
                    Button {
                        guard !confirmed else { return }
                        confirmed = true
                        dismiss()
                        delete()
                    } label: {
                        Text(button)
                            .font(Typeface.callout.weight(.semibold))
                            .foregroundStyle(theme.danger.color)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity, minHeight: Metric.headerButton)
                            .padding(.horizontal, Space.s4)
                            .neumorphic(.subtle, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(SoftPress())
                }
            }
            .padding(Space.s4)
            .padding(.top, Space.s3)
            .background(GeometryReader { proxy in
                Color.clear.onAppear { height = proxy.size.height }
                    .onChange(of: proxy.size.height) { _, new in height = new }
            })
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Backdrop().ignoresSafeArea())
        .presentationDetents(height > 0 ? [.height(height)] : [.medium])
        .presentationDragIndicator(.visible)
    }
}

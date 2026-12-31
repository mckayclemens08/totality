import SwiftUI

/// One descriptor for a row action so swipe edges and hold menus share exact labels, icons, and handlers
/// (Rulings C2 and C3: nothing is reachable by swipe only).
public struct RowAction: Identifiable {
    public enum Role: Sendable, Equatable {
        /// Positive leading action (e.g., Read, Done, Reply, Pin, Star).
        case positive
        /// Secondary neutral action (e.g., Mute, Archive, Move).
        case tidy
        /// Destructive action (e.g., Delete, Remove).
        case destructive
    }

    public let id: String
    public let title: String
    public let systemImage: String
    public let role: Role
    public let action: () -> Void

    public init(id: String? = nil, _ title: String, systemImage: String, role: Role = .positive, action: @escaping () -> Void) {
        self.id = id ?? title
        self.title = title
        self.systemImage = systemImage
        self.role = role
        self.action = action
    }

    func tint(in theme: Theme) -> Color {
        switch role {
        case .positive: theme.teal.color
        case .tidy: theme.blue.color
        case .destructive: theme.danger.color
        }
    }
}

/// Row swipes for rows that share one card and so can't sit in a `List`. Swiping right far enough does
/// `leading`; swiping left shows `trailing` to tap. Both must also be in the row's hold menu.
private struct SwipeInCard: ViewModifier {
    let leading: RowAction
    let trailing: RowAction
    @State private var drag = 0.0
    @State private var open = false
    private let reach = 80.0

    func body(content: Content) -> some View {
        let offset = min(max(drag + (open ? -reach : 0), -reach), reach)
        content
            .disabled(offset != 0)
            .offset(x: offset)
            .background {
                HStack {
                    if offset > 0 { button(leading) }
                    Spacer(minLength: 0)
                    if offset < 0 { button(trailing) }
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .simultaneousGesture(
                DragGesture(minimumDistance: 24)
                    .onChanged { value in
                        guard abs(value.translation.width) > abs(value.translation.height) * 2 || drag != 0 else { return }
                        drag = value.translation.width
                    }
                    .onEnded { _ in
                        let end = drag + (open ? -reach : 0)
                        drag = 0
                        open = end <= -reach / 2
                        if end >= reach { leading.action() }
                    }
            )
            .accessibilityAction(named: leading.title) { leading.action() }
            .accessibilityAction(named: trailing.title) { trailing.action() }
    }

    private func button(_ item: RowAction) -> some View {
        Button {
            open = false
            item.action()
        } label: {
            Label(item.title, systemImage: item.systemImage)
                .labelStyle(.iconOnly)
                .frame(width: reach)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .foregroundStyle(item.tint(in: Theme.current))
        .accessibilityLabel(item.title)
    }
}

extension View {
    public func swipeInCard(leading: RowAction, trailing: RowAction) -> some View {
        modifier(SwipeInCard(leading: leading, trailing: trailing))
    }

    /// Applies standard Totality row swipes AND mirrors every action into the row's hold menu
    /// (Rulings C2 and C3).
    /// - `leading`: swiping right does the good thing (read, done, reply, pin, star).
    /// - `trailing`: swiping left does the tidy-up (archive, delete).
    /// - `menuExtras`: additional actions shown only in the hold menu.
    public func standardRowActions(
        leading: [RowAction] = [],
        trailing: [RowAction] = [],
        menuExtras: [RowAction] = []
    ) -> some View {
        let theme = Theme.current
        return self
            .swipeActions(edge: .leading, allowsFullSwipe: leading.count == 1) {
                ForEach(leading) { item in
                    Button(action: item.action) {
                        Label(item.title, systemImage: item.systemImage)
                    }
                    .tint(item.tint(in: theme))
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                ForEach(trailing) { item in
                    Button(role: item.role == .destructive ? .destructive : nil, action: item.action) {
                        Label(item.title, systemImage: item.systemImage)
                    }
                    .tint(item.tint(in: theme))
                }
            }
            .contextMenu {
                ForEach(leading + menuExtras) { item in
                    Button(role: item.role == .destructive ? .destructive : nil, action: item.action) {
                        Label(item.title, systemImage: item.systemImage)
                    }
                }
                if !trailing.isEmpty && (!leading.isEmpty || !menuExtras.isEmpty) {
                    Divider()
                }
                ForEach(trailing) { item in
                    Button(role: item.role == .destructive ? .destructive : nil, action: item.action) {
                        Label(item.title, systemImage: item.systemImage)
                    }
                }
            }
    }
}

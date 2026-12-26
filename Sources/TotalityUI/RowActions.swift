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

extension View {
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

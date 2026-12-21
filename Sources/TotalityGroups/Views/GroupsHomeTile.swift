import SwiftUI
import TotalityUI

public struct GroupsHomeTile: View {
    private let model: GroupsModel
    private let size: TileSize
    private let select: @MainActor (String) -> Void

    public init(model: GroupsModel, size: TileSize, select: @escaping @MainActor (String) -> Void) {
        self.model = model
        self.size = size
        self.select = select
    }

    public var body: some View {
        let rows = model.homeRows
        let total = rows.reduce(0) { $0 + $1.count }
        VStack(alignment: .leading, spacing: Metric.tileRowGap) {
            HStack(spacing: Space.s2) {
                TileHeader("Groups", systemImage: "person.3")
                Spacer(minLength: 0)
                if total > 0 { TileCount(total) }
            }
            if rows.isEmpty {
                Text(model.homeStatus).font(Typeface.callout)
            } else {
                TileList(Array(rows.prefix(size == .small ? 1 : size == .medium ? 2 : 8)), isCentered: true) { row in
                    HStack(spacing: Space.s2) {
                        VStack(alignment: .leading, spacing: Space.s1) {
                            HStack(spacing: Space.s1) {
                                Text(row.group.name).font(Typeface.tileRow.weight(.medium))
                                if row.group.isPublic {
                                    Text("Public")
                                        .font(Typeface.micro)
                                        .foregroundStyle(Theme.current.textSecondary.color)
                                        .padding(.horizontal, Space.s1)
                                        .background(Capsule().fill(Theme.current.highlight.color))
                                        .accessibilityLabel("Public group")
                                }
                            }
                            if !row.activity.isEmpty {
                                Text(row.activity).font(Typeface.tileDetail)
                                    .foregroundStyle(Theme.current.textSecondary.color)
                            }
                        }
                        .lineLimit(1)
                        Spacer(minLength: 0)
                        if row.count > 0 && rows.count > 1 { TileCount(row.count) }
                    }
                    .tileLink(row.label) { select(row.id) }
                }
            }
        }
        .foregroundStyle(Theme.current.textPrimary.color)
        .tilePadding()
    }
}

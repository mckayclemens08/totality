import SwiftUI

/// One button of the writing bar, between the two menus and the end.
public struct WritingRowTool: Identifiable {
    let name: String
    let symbol: String
    let selected: Bool
    let action: () -> Void
    public var id: String { name }

    public init(_ name: String, _ symbol: String, selected: Bool = false, action: @escaping () -> Void) {
        self.name = name
        self.symbol = symbol
        self.selected = selected
        self.action = action
    }
}

/// The one writing bar, for docs, Journal, Drive text and Mail: Insert, formatting, then the common marks. A place
/// that can't keep a format leaves its button out.
public struct WritingRow<Insert: View, Formatting: View>: View {
    private let tools: [WritingRowTool]
    private let inserts: Bool
    private let insert: Insert
    private let formatting: Formatting

    public init(tools: [WritingRowTool], inserts: Bool = true,
                @ViewBuilder insert: () -> Insert, @ViewBuilder formatting: () -> Formatting) {
        self.tools = tools
        self.inserts = inserts
        self.insert = insert()
        self.formatting = formatting()
    }

    public var body: some View {
        HStack(spacing: 0) {
            if inserts { menu("Insert block", "plus") { insert } }
            menu("Formatting", "textformat.size") { formatting }
            ForEach(tools) { tool in
                Button(action: tool.action) {
                    Image(systemName: tool.symbol)
                        .frame(maxWidth: .infinity, minHeight: Metric.headerButton)
                        .background { if tool.selected { Circle().fill(Theme.current.chip.color) } }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tool.name)
                .accessibilityAddTraits(tool.selected ? .isSelected : [])
            }
        }
        .font(Typeface.callout)
        // One line over the page, so its letters stop growing before they're cut off.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .foregroundStyle(Theme.current.textPrimary.color)
        .padding(.horizontal, Space.s2)
        .padding(.vertical, Space.s1)
        .neumorphic(.raised, in: Capsule())
    }

    private func menu(_ name: String, _ symbol: String, @ViewBuilder items: () -> some View) -> some View {
        Menu {
            items()
        } label: {
            Image(systemName: symbol)
                .frame(maxWidth: .infinity, minHeight: Metric.headerButton)
                .contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        .accessibilityLabel(name)
    }
}

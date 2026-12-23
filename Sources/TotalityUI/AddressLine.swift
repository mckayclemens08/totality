import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// An address people are meant to hand out, with Copy and Share right beside it. Mail and the account
/// screen both show the person's own address this way.
public struct AddressLine: View {
    /// How long "Copied" stays before the button reads Copy again.
    private static let copiedTime = Duration.seconds(2)

    private let label: String
    private let address: String
    @State private var copied = false
    @Environment(\.dynamicTypeSize) private var typeSize

    public init(_ label: String, address: String) {
        self.label = label
        self.address = address
    }

    public var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s1) {
            Text(label)
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
            Text(address)
                .font(Typeface.callout)
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                .minimumScaleFactor(0.8)
                .textSelection(.enabled)
            SideBySide(spacing: Space.s2) {
                HeaderPill(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") { copy() }
                SharePill(item: address)
            }
            .padding(.top, Space.s1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: Self.copiedTime)
            copied = false
        }
    }

    private func copy() {
        copied = Clipboard.copy(address)
    }
}

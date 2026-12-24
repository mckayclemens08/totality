import SwiftUI

/// A status card above content that can still be read, including when the device is offline.
public struct StateBanner: View {
    private let title: String
    private let systemImage: String
    private let detail: String?
    private let retry: (() -> Void)?
    private var isProblem = false
    private var actions: AnyView?

    /// For a state with an answer of its own, such as Accept and Decline.
    public init<Actions: View>(
        _ title: String, systemImage: String, detail: String? = nil, isProblem: Bool, @ViewBuilder actions: () -> Actions
    ) {
        self.init(title, systemImage: systemImage, detail: detail)
        self.isProblem = isProblem
        self.actions = AnyView(actions())
    }

    public init(
        _ title: String, systemImage: String = "wifi.slash", detail: String? = nil, retry: (() -> Void)? = nil
    ) {
        self.title = title
        self.systemImage = systemImage
        self.detail = detail
        self.retry = retry
    }

    public var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s3) {
                Image(systemName: systemImage)
                    .font(Typeface.callout)
                    .foregroundStyle((isProblem ? theme.danger : theme.textSecondary).color)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(title)
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textPrimary.color)
                    if let detail {
                        Text(detail)
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            if let retry {
                HeaderPill("Try again", isProminent: true, action: retry)
            }
            actions
        }
        .itemCard()
    }
}

/// An opening state with the module name, a readable status and decorative placeholder rows.
public struct LoadingCard: View {
    private let module: String
    private let status: String
    private let detail: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    public init(_ module: String, status: String, detail: String? = nil) {
        self.module = module
        self.status = status
        self.detail = detail
    }

    public var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s3) {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s2))
                : AnyLayout(HStackLayout(spacing: Space.s2))
            layout {
                Text(module)
                    .textCase(.uppercase)
                    .font(Typeface.tileLabel)
                    .tracking(Typeface.tileLabelTracking)
                    .foregroundStyle(theme.textSecondary.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(status)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textPrimary.color)
                    .padding(.horizontal, Space.s3)
                    .padding(.vertical, Space.s1)
                    .background(theme.textPrimary.color.opacity(Glass.chip), in: Capsule())
            }
            VStack(alignment: .leading, spacing: Space.s2) {
                PlaceholderLine(height: Space.s5, fraction: 0.60)
                PlaceholderLine(height: Space.s3, fraction: 0.85)
                PlaceholderLine(height: Space.s3, fraction: 0.70)
                PlaceholderRow(first: 0.80, second: 0.50)
                    .padding(.top, Space.s2)
                PlaceholderRow(first: 0.70, second: 0.40)
            }
            .accessibilityHidden(true)
            if let detail {
                Text(detail)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .itemCard()
        .accessibilityElement(children: .combine)
    }

}

private struct PlaceholderLine: View {
    let height: CGFloat
    let fraction: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: Radius.sm)
            .fill(Theme.current.textPrimary.color.opacity(Glass.chip))
            .frame(height: height)
            .scaleEffect(x: fraction, y: 1, anchor: .leading)
    }
}

/// A person or item that hasn't loaded yet. Decorative.
public struct PlaceholderRow: View {
    private let first: CGFloat
    private let second: CGFloat

    public init(first: CGFloat, second: CGFloat) {
        self.first = first
        self.second = second
    }

    public var body: some View {
        HStack(spacing: Space.s3) {
            Circle()
                .fill(Theme.current.textPrimary.color.opacity(Glass.chip))
                .frame(width: Space.s6, height: Space.s6)
            VStack(spacing: Metric.tileBleed) {
                PlaceholderLine(height: Space.s3, fraction: first)
                PlaceholderLine(height: Space.s3, fraction: second)
            }
        }
        .accessibilityHidden(true)
    }
}

extension View {
    /// One card that is all a page has to say: at the top, the usual gap under the title, and scrolling
    /// once its words are taller than the page. Inside a page that already scrolls it only takes its place.
    public func statePage(top: CGFloat = Space.s4, sides: CGFloat = Space.s4) -> some View {
        let card = padding(.horizontal, sides).padding(.top, top).padding(.bottom, Space.s4)
        return ViewThatFits(in: .vertical) {
            card.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            ScrollView { card.frame(maxWidth: .infinity) }.topScrollFade()
        }
    }
}

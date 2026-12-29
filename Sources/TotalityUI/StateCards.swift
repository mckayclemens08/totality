import SwiftUI

extension EnvironmentValues {
    /// True when the device is offline (or forced offline in Debug state checks),
    /// so every real screen renders the shared `OfflineLine` inline without floating overlays.
    @Entry public var isOffline = false
}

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

/// Thin inline offline notice shown above saved content — never a blocking wall (Ruling C7).
public struct OfflineLine: View {
    private let message: String

    public init(_ message: String = "Offline. Showing what’s saved.") {
        self.message = message
    }

    public var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s2) {
            Image(systemName: "wifi.slash")
                .font(Typeface.caption)
                .accessibilityHidden(true)
            Text(message)
                .font(Typeface.caption)
        }
        .foregroundStyle(theme.textSecondary.color)
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, Space.s1)
        .accessibilityElement(children: .combine)
    }
}

/// Floating pill announcing newly arrived items without moving what the person is reading (Ruling A4).
public struct NewItemsPill: View {
    private let title: String
    private let action: () -> Void

    public init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    public init(count: Int, noun: String = "new", action: @escaping () -> Void) {
        self.init("\(max(1, count)) \(noun)", action: action)
    }

    public var body: some View {
        let theme = Theme.current
        Button(action: action) {
            HStack(spacing: Space.s2) {
                Image(systemName: "arrow.up")
                    .font(Typeface.caption.weight(.semibold))
                    .accessibilityHidden(true)
                Text(title)
                    .font(Typeface.caption.weight(.semibold))
            }
            .foregroundStyle(theme.accentOn.color)
            .padding(.horizontal, Space.s4)
            .padding(.vertical, Space.s2)
            .background(theme.accent.color, in: Capsule())
            .shadow(color: theme.shadowDark.color.opacity(2), radius: 10, x: 0, y: 4)
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel(title)
    }
}

/// Shared failed-refresh banner above saved content matching the approved mockup (Ruling C7).
/// When `hasSaved` is false, omits "Showing what’s saved" so empty states never imply data loss.
public struct FailedRefreshCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    private let title: String
    private let detail: String?
    private let onRetry: () -> Void

    public init(
        _ title: String = "Couldn’t get anything new",
        detail: String? = "Showing what’s saved",
        onRetry: @escaping () -> Void
    ) {
        self.title = title
        self.detail = detail
        self.onRetry = onRetry
    }

    public init(
        hasSaved: Bool,
        _ title: String = "Couldn’t get anything new",
        onRetry: @escaping () -> Void
    ) {
        self.title = title
        self.detail = hasSaved ? "Showing what’s saved" : nil
        self.onRetry = onRetry
    }

    public var body: some View {
        let theme = Theme.current
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: Space.s3) {
                    HStack(alignment: .top, spacing: Space.s3) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(Typeface.callout)
                            .foregroundStyle(theme.clay.color)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: Space.hairline * 2) {
                            Text(title)
                                .font(Typeface.callout)
                                .foregroundStyle(theme.textPrimary.color)
                                .fixedSize(horizontal: false, vertical: true)
                            if let detail {
                                Text(detail)
                                    .font(Typeface.caption)
                                    .foregroundStyle(theme.textSecondary.color)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    HeaderPill("Try again", expands: true, action: onRetry)
                }
            } else {
                HStack(spacing: Space.s3) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(Typeface.callout)
                        .foregroundStyle(theme.clay.color)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: Space.hairline * 2) {
                        Text(title)
                            .font(Typeface.callout)
                            .foregroundStyle(theme.textPrimary.color)
                        if let detail {
                            Text(detail)
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    HeaderPill("Try again", action: onRetry)
                }
            }
        }
        .itemCard()
        .accessibilityElement(children: .contain)
    }
}

/// Shared skeleton placeholder list for first-ever loads — replaces one-off full-page spinners (Ruling A3, GAP-66).
public struct SkeletonList: View {
    private let count: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    public init(rows: Int = 5) {
        self.count = max(1, rows)
    }

    public var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { index in
                if index > 0 {
                    Divider().overlay(Theme.current.line.color)
                }
                PlaceholderRow(
                    first: index.isMultiple(of: 2) ? 0.72 : 0.58,
                    second: index.isMultiple(of: 2) ? 0.45 : 0.65
                )
                .padding(.vertical, Space.s3)
            }
        }
        .padding(.horizontal, Space.s4)
        .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .opacity(!reduceMotion && pulse ? 0.65 : 1)
        .animation(reduceMotion ? nil : Motion.pulse, value: pulse)
        .onAppear { pulse = true }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading")
    }
}

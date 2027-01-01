import Foundation
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Single source of truth for notice display durations (Ruling C4, GAP-71).
public enum NoticeDuration {
    /// Four seconds for plain informational notices.
    public static let plain: TimeInterval = 4
    /// Five seconds for notices with an Undo button, and longer with VoiceOver on, which has to read its
    /// way to the button.
    public static var undo: TimeInterval {
        #if os(iOS)
        if Thread.isMainThread, MainActor.assumeIsolated({ UIAccessibility.isVoiceOverRunning }) { return spokenUndo }
        #endif
        return shortUndo
    }
    static let shortUndo: TimeInterval = 5
    static let spokenUndo: TimeInterval = 15

    public static func seconds(hasUndo: Bool) -> TimeInterval {
        hasUndo ? undo : plain
    }
}

/// One transient notice shown at the bottom of the screen above the bottom bar (Ruling C4, GAP-71).
public struct ToastNotice: Identifiable, Equatable {
    public let id: UUID
    public let message: String
    public let expiresAt: Date
    public let hasUndo: Bool

    public init(id: UUID = UUID(), message: String, hasUndo: Bool = false, now: Date = Date()) {
        self.id = id
        self.message = message
        self.hasUndo = hasUndo
        self.expiresAt = now.addingTimeInterval(NoticeDuration.seconds(hasUndo: hasUndo))
    }
}

/// Shared toast pill matching the approved mockup (`app.css .toast`).
public struct ToastNoticeView: View {
    let notice: ToastNotice
    let onUndo: (() -> Void)?
    let onDismiss: () -> Void

    public init(notice: ToastNotice, onUndo: (() -> Void)? = nil, onDismiss: @escaping () -> Void) {
        self.notice = notice
        self.onUndo = onUndo
        self.onDismiss = onDismiss
    }

    public var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s3) {
            Text(notice.message)
                .font(Typeface.callout)
                .foregroundStyle(theme.accentOn.color)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)
            if notice.hasUndo, let onUndo {
                Button(action: onUndo) {
                    Text("Undo")
                        .font(Typeface.callout.weight(.semibold))
                        .foregroundStyle(theme.accentOn.color)
                        .fixedSize()
                        .touchTarget()
                }
                .buttonStyle(SoftPress())
                .accessibilityLabel("Undo")
            }
        }
        .padding(.horizontal, Space.s5)
        .padding(.vertical, Space.s2)
        .frame(minHeight: Metric.headerButton + Space.s2)
        .background(theme.accent.color, in: Capsule())
        .shadow(color: theme.shadowDark.color.opacity(2), radius: 12, x: 0, y: 6)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isStaticText)
    }
}

private struct ToastOverlayModifier: ViewModifier {
    @Binding var notice: ToastNotice?
    let bottomInset: CGFloat
    let onUndo: (() -> Void)?

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let notice {
                ToastNoticeView(
                    notice: notice,
                    onUndo: onUndo.map { action in
                        {
                            self.notice = nil
                            action()
                        }
                    },
                    onDismiss: { self.notice = nil }
                )
                .padding(.horizontal, Space.s4)
                .padding(.bottom, bottomInset)
                .transition(.opacity)
                .id(notice.id)
                .task(id: notice.id) {
                    let wait = max(0, notice.expiresAt.timeIntervalSinceNow)
                    try? await Task.sleep(for: .seconds(wait))
                    guard !Task.isCancelled, self.notice?.id == notice.id else { return }
                    withMotion(Motion.snappy) {
                        self.notice = nil
                    }
                }
            }
        }
        .motion(Motion.snappy, value: notice?.id)
    }
}

extension View {
    /// Displays a transient notice pill at one consistent spot for 4s (or 5s with Undo).
    public func toastNotice(
        _ notice: Binding<ToastNotice?>,
        bottomInset: CGFloat = Space.s5,
        onUndo: (() -> Void)? = nil
    ) -> some View {
        modifier(ToastOverlayModifier(notice: notice, bottomInset: bottomInset, onUndo: onUndo))
    }
}

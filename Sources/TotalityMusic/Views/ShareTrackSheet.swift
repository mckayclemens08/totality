import SwiftUI
import TotalityCore
import TotalityUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Preview sheet for sharing a public track link to Messages, Social, or the pasteboard.
/// Never sends or posts automatically; Messages and Social open drafts that require their own tap.
struct ShareTrackSheet: View {
    let model: MusicModel
    let item: MusicShareItem
    let onHandoff: (@escaping () -> Void) -> Void
    @Environment(\.dismiss) private var dismiss
    /// Which link was last copied.
    @State private var copied: URL?

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Metric.tileGap) {
                    GlassGroup {
                        VStack(alignment: .leading, spacing: Space.s1) {
                            Text("TRACK")
                                .font(Typeface.tileLabel)
                                .tracking(Typeface.tileLabelTracking)
                                .foregroundStyle(theme.textSecondary.color)
                            Text(item.headline)
                                .font(Typeface.headline)
                                .foregroundStyle(theme.textPrimary.color)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(item.url.absoluteString)
                                .font(Typeface.caption)
                                .foregroundStyle(theme.accent.color)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("Public provider link only. No playback history or timestamps.")
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, Space.s2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    VStack(spacing: Space.s2) {
                        if let onSendToChat = model.onSendToChat {
                            HeaderPill(ShareWords.chat, systemImage: "bubble.left", isProminent: true, expands: true) {
                                onHandoff { onSendToChat(item.chatRequest()) }
                                dismiss()
                            }
                        }
                        if let onShareToSocial = model.onShareToSocial {
                            HeaderPill(ShareWords.social, systemImage: "person.2", expands: true) {
                                onHandoff { onShareToSocial(item.socialDraft()) }
                                dismiss()
                            }
                        }
                        HeaderPill(copied == item.url ? "Copied link" : "Copy link",
                                   systemImage: copied == item.url ? "checkmark" : "doc.on.doc", expands: true) {
                            copy(item.shareText, link: item.url)
                        }
                        ForEach(item.otherServiceLinks, id: \.url) { other in
                            HeaderPill(copied == other.url ? "Copied link" : "Copy link for \(other.source.displayName)",
                                       systemImage: copied == other.url ? "checkmark" : "doc.on.doc", expands: true) {
                                copy(other.url.absoluteString, link: other.url)
                            }
                        }
                    }
                }
                .padding(.horizontal, Space.s4)
                .padding(.vertical, Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("Share track", close: "Cancel", onClose: { dismiss() })
        }
        .halfSheet()
    }

    private func copy(_ text: String, link: URL) {
        let ok = Clipboard.copy(text)
        withMotion(Motion.snappy) { copied = ok ? link : nil }
    }
}

extension View {
    func trackSharePreview(
        _ item: Binding<MusicShareItem?>, model: MusicModel, onHandoff: @escaping (@escaping () -> Void) -> Void
    ) -> some View {
        modifier(TrackSharePreview(item: item, model: model, onHandoff: onHandoff))
    }
}

private struct TrackSharePreview: ViewModifier {
    @Binding var item: MusicShareItem?
    let model: MusicModel
    let onHandoff: (@escaping () -> Void) -> Void
    @State private var pending: (() -> Void)?

    func body(content: Content) -> some View {
        content.sheet(item: $item, onDismiss: {
            guard let pending else { return }
            self.pending = nil
            onHandoff(pending)
        }) { item in
            ShareTrackSheet(model: model, item: item) { pending = $0 }
        }
    }
}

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
    @State private var copied = false

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Metric.tileGap) {
                    GlassGroup {
                        VStack(alignment: .leading, spacing: Space.s1) {
                            Text("SHARED TRACK LINK")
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
                            HeaderPill("Send in Messages… (opens draft)", systemImage: "paperplane", isProminent: true, expands: true) {
                                onHandoff { onSendToChat(item.chatRequest()) }
                                dismiss()
                            }
                        }
                        if let onShareToSocial = model.onShareToSocial {
                            HeaderPill("Draft Social post… (opens composer)", systemImage: "square.and.pencil", expands: true) {
                                onHandoff { onShareToSocial(item.socialDraft()) }
                                dismiss()
                            }
                        }
                        HeaderPill(copied ? "Copied link" : "Copy link", systemImage: copied ? "checkmark" : "doc.on.doc", expands: true) {
                            copyLink()
                        }
                    }
                }
                .padding(.horizontal, Space.s4)
                .padding(.vertical, Space.s3)
            }
            .background(Backdrop())
            .navigationTitle("Share track")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func copyLink() {
        #if canImport(UIKit)
        UIPasteboard.general.string = item.url.absoluteString
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.url.absoluteString, forType: .string)
        #endif
        withMotion(Motion.snappy) { copied = true }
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

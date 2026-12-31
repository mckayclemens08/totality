import SwiftUI
import TotalityCore
import TotalityUI

/// Compact controls for the active app-wide audio transport.
public struct ReaderMiniPlayer: View {
    private let transport: AudioTransportCoordinator
    private let listen: ListenController?
    private let open: (NowPlayingSummary) -> Void

    public init(transport: AudioTransportCoordinator, listen: ListenController? = nil, onOpen: @escaping (NowPlayingSummary) -> Void) {
        self.transport = transport
        self.listen = listen
        self.open = onOpen
    }

    public var body: some View {
        if let summary = transport.summary {
            let theme = Theme.current
            VStack(spacing: Space.s1) {
                HStack(spacing: Space.s1) {
                    Button {
                        transport.openActiveItem(using: open)
                    } label: {
                        VStack(alignment: .leading, spacing: Space.s1) {
                            Text(summary.title)
                                .font(Typeface.callout)
                                .foregroundStyle(theme.textPrimary.color)
                            if !summary.subtitle.isEmpty {
                                Text(summary.subtitle)
                                    .font(Typeface.caption)
                                    .foregroundStyle(theme.textSecondary.color)
                            }
                        }
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: Metric.headerButton, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .accessibilityHint("Opens the player")

                    control(.skipBackward, icon: "backward.end.fill", label: "Skip backward")
                    control(.togglePlayPause, icon: summary.isPlaying ? "pause.fill" : "play.fill",
                            label: summary.isPlaying ? "Pause" : "Play")
                    control(.skipForward, icon: "forward.end.fill", label: "Skip forward")
                    control(.stop, icon: "stop.fill", label: "Stop")
                }
                ProgressView(value: summary.progress)
                    .tint(theme.accent.color)
                    .accessibilityLabel("Playback progress")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, Space.s3)
            .padding(.vertical, Space.s2)
            .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.md))
            .modifier(ListenQueueGesture(listen: summary.module == .reader ? listen : nil))
        }
    }

    private func control(_ action: AudioTransportCoordinator.Action, icon: String, label: String) -> some View {
        let enabled = transport.canPerform(action)
        let theme = Theme.current
        return Button {
            transport.perform(action)
        } label: {
            Image(systemName: icon)
                .font(Typeface.callout)
                .foregroundStyle(enabled ? theme.textPrimary.color : theme.textTertiary.color)
                .fixedIcon()
                .frame(width: Metric.headerButton, height: Metric.headerButton)
                .contentShape(Rectangle())
        }
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
}

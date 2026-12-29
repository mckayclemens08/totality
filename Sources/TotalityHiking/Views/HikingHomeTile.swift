import SwiftUI
import TotalityCore
import TotalityUI

/// Hiking's home tile (issue 240). Small is the last hike, medium is the month so far, and large lists the
/// trails nearby. A hike being recorded takes over every size.
public struct HikingHomeTile: View {
    private let model: HikingModel
    private let size: TileSize
    private let onOpen: @MainActor () -> Void

    public init(model: HikingModel, size: TileSize, onOpen: @escaping @MainActor () -> Void = {}) {
        self.model = model
        self.size = size
        self.onOpen = onOpen
    }

    public var body: some View {
        Group {
            if let recording = model.recording {
                recordingFace(recording)
            } else {
                switch size {
                case .small: small
                case .medium: medium.tilePadding()
                case .large: large.tilePadding()
                }
            }
        }
    }

    private func quiet(_ line: String) -> some View {
        TileQuiet("Hiking", line: line).tilePadding()
    }

    private func recordingFace(_ recording: HikingModel.Recording) -> some View {
        ZStack {
            SceneArt(SceneArt.trailName)
            LinearGradient(
                stops: [
                    .init(color: Color.black.opacity(0.35), location: 0),
                    .init(color: Color.black.opacity(0.05), location: 0.4),
                    .init(color: Color.black.opacity(0.65), location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            VStack(alignment: .leading, spacing: 2) {
                TileHeader(recording.track.isPaused ? "Paused" : "Recording", systemImage: "record.circle", onPhoto: true)
                Spacer(minLength: 0)
                Text(model.units.distance(recording.track.metres))
                    .font(.custom("Geist", size: 28, relativeTo: .title).weight(.light))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                Text(recording.title)
                    .font(.custom("Geist", size: 13, relativeTo: .footnote))
                    .foregroundStyle(Color.white.opacity(0.9))
                    .lineLimit(1)
            }
            .padding(EdgeInsets(top: 14, leading: 16, bottom: 16, trailing: 16))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var small: some View {
        let last = model.hikes.first
        let nearby = model.nearby.first
        if let last {
            trailCard(title: last.title, subtitle: Self.distanceText(last.metres, units: model.units), targetID: last.id.uuidString)
        } else if let nearby {
            trailCard(title: nearby.name, subtitle: Self.distanceText(nearby.metres, units: model.units), targetID: nearby.id)
        } else {
            quiet("Record a hike or find trails nearby")
        }
    }

    private static func distanceText(_ metres: Double, units: HikeUnits) -> String {
        #if DEBUG
        if let override = DebugSampleAssets.hikingSubtitleOverride { return override }
        #endif
        return units.distance(metres)
    }

    private func trailCard(title: String, subtitle: String, targetID: String) -> some View {
        ZStack {
            SceneArt(SceneArt.trailName)
            LinearGradient(
                stops: [
                    .init(color: Color.black.opacity(0.32), location: 0),
                    .init(color: Color.black.opacity(0.02), location: 0.45),
                    .init(color: Color.black.opacity(0.62), location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            VStack(alignment: .leading, spacing: 2) {
                TileHeader("Hiking", systemImage: "figure.hiking", onPhoto: true)
                Spacer(minLength: 0)
                Text(title)
                    .font(.custom("Geist", size: 16, relativeTo: .callout).weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.custom("Geist", size: 13, relativeTo: .footnote))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .lineLimit(1)
            }
            .padding(EdgeInsets(top: 14, leading: 16, bottom: 16, trailing: 16))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .tileLink(title) {
            model.requestedItem = targetID
            onOpen()
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var medium: some View {
        let theme = Theme.current
        let month = model.month()
        if model.hikes.isEmpty {
            nearbyList(limit: 2)
        } else {
            VStack(alignment: .leading, spacing: Space.s1) {
                TileHeader("Hiking", systemImage: "figure.hiking")
                Text(model.units.distance(month.metres))
                    .font(Typeface.display)
                    .monospacedDigit()
                    .foregroundStyle(theme.textPrimary.color)
                Text("This month · \(month.count == 1 ? "1 hike" : "\(month.count) hikes")")
                    .font(Typeface.tileDetail)
                    .foregroundStyle(theme.textSecondary.color)
                if let last = model.hikes.first {
                    Text("Last: \(last.title)")
                        .font(Typeface.tileDetail)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var large: some View {
        nearbyList(limit: 5)
    }

    @ViewBuilder
    private func nearbyList(limit: Int) -> some View {
        let theme = Theme.current
        if model.nearby.isEmpty {
            quiet(model.nearbyState == .offline ? "You're offline. Saved trails still open." : "Open Hiking to find trails nearby")
        } else {
            VStack(alignment: .leading, spacing: Space.s2) {
                TileHeader("Hiking · Nearby", systemImage: "figure.hiking")
                ForEach(model.nearby.prefix(limit)) { trail in
                    HStack(spacing: Space.s2) {
                        Text(trail.name)
                            .font(Typeface.tileRow)
                            .foregroundStyle(theme.textPrimary.color)
                            .lineLimit(1)
                        Spacer(minLength: Space.s1)
                        Text(model.units.distance(trail.metres))
                            .font(Typeface.tileDetail)
                            .monospacedDigit()
                            .foregroundStyle(theme.textSecondary.color)
                        DifficultyBadge(difficulty: trail.difficulty, short: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .onTapGesture { onOpen() }
        }
    }
}

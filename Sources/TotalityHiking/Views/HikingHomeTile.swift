import SwiftUI
import TotalityCore
import TotalityUI

/// Encrypted on-device snapshot copy of Hiking's Home trail card (HOME-17).
public struct HikingHomeCopy: Codable, Equatable, Sendable {
    public let header: String
    public let title: String
    public let subtitle: String
    public let targetID: String?
    public let isRecording: Bool

    public init(header: String, title: String, subtitle: String, targetID: String?, isRecording: Bool) {
        self.header = header
        self.title = title
        self.subtitle = subtitle
        self.targetID = targetID
        self.isRecording = isRecording
    }
}

/// Shared illustrated trail card used by both live `HikingHomeTile` and saved `SavedHikingHomeTile`.
struct HikingTrailCard: View {
    let copy: HikingHomeCopy
    let onTap: (() -> Void)?

    var body: some View {
        let card = ZStack {
            SceneArt(SceneArt.trailName)
            LinearGradient(
                stops: [
                    .init(color: Color.black.opacity(copy.isRecording ? 0.35 : 0.32), location: 0),
                    .init(color: Color.black.opacity(copy.isRecording ? 0.05 : 0.02), location: copy.isRecording ? 0.4 : 0.45),
                    .init(color: Color.black.opacity(copy.isRecording ? 0.65 : 0.62), location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            VStack(alignment: .leading, spacing: 2) {
                TileHeader(copy.header, systemImage: copy.isRecording ? "record.circle" : "figure.hiking", onPhoto: true)
                Spacer(minLength: 0)
                if copy.isRecording {
                    Text(copy.subtitle)
                        .font(.custom("Geist", size: 28, relativeTo: .title).weight(.light))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                    Text(copy.title)
                        .font(.custom("Geist", size: 13, relativeTo: .footnote))
                        .foregroundStyle(Color.white.opacity(0.9))
                        .lineLimit(1)
                } else {
                    Text(copy.title)
                        .font(.custom("Geist", size: 16, relativeTo: .callout).weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(copy.subtitle)
                        .font(.custom("Geist", size: 13, relativeTo: .footnote))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .lineLimit(1)
                }
            }
            .padding(EdgeInsets(top: 14, leading: 16, bottom: 16, trailing: 16))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        if let onTap {
            card.tileLink(copy.title, action: onTap)
                .accessibilityElement(children: .combine)
        } else {
            card.accessibilityElement(children: .combine)
        }
    }
}

/// Saved Hiking Home tile rendering the exact live trail card while live Hiking loads.
public struct SavedHikingHomeTile: View {
    private let copy: HikingHomeCopy
    private let onOpenTarget: @MainActor (String?) -> Void

    public init(copy: HikingHomeCopy, onOpenTarget: @escaping @MainActor (String?) -> Void = { _ in }) {
        self.copy = copy
        self.onOpenTarget = onOpenTarget
    }

    public var body: some View {
        HikingTrailCard(copy: copy, onTap: copy.targetID.map { id in { onOpenTarget(id) } })
    }
}

extension HikingModel {
    public var homeCopy: HikingHomeCopy? {
        guard phase == .ready else { return nil }
        if let recording {
            return HikingHomeCopy(
                header: recording.track.isPaused ? "Paused" : "Recording",
                title: recording.title,
                subtitle: units.distance(recording.track.metres),
                targetID: nil,
                isRecording: true
            )
        }
        if let last = hikes.first {
            return HikingHomeCopy(
                header: "Hiking",
                title: last.title,
                subtitle: units.homeDistance(last.metres),
                targetID: last.id.uuidString,
                isRecording: false
            )
        }
        if let nearby = nearby.first {
            return HikingHomeCopy(
                header: "Hiking",
                title: nearby.name,
                subtitle: units.homeDistance(nearby.metres),
                targetID: nearby.id,
                isRecording: false
            )
        }
        return nil
    }
}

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
        HikingTrailCard(
            copy: HikingHomeCopy(
                header: recording.track.isPaused ? "Paused" : "Recording",
                title: recording.title,
                subtitle: model.units.distance(recording.track.metres),
                targetID: nil,
                isRecording: true
            ),
            onTap: nil
        )
    }

    @ViewBuilder
    private var small: some View {
        let last = model.hikes.first
        let nearby = model.nearby.first
        if let last {
            trailCard(title: last.title, subtitle: model.units.homeDistance(last.metres), targetID: last.id.uuidString)
        } else if let nearby {
            trailCard(title: nearby.name, subtitle: model.units.homeDistance(nearby.metres), targetID: nearby.id)
        } else {
            quiet("Record a hike or find trails nearby")
        }
    }

    private func trailCard(title: String, subtitle: String, targetID: String) -> some View {
        HikingTrailCard(
            copy: HikingHomeCopy(header: "Hiking", title: title, subtitle: subtitle, targetID: targetID, isRecording: false),
            onTap: {
                model.requestedItem = targetID
                onOpen()
            }
        )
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

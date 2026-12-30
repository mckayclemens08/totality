import AVKit
import SwiftUI
import TotalityCore
import TotalityUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - Status marks (13×13 monochrome vector shapes matching photos-open-once.html)

/// Monochrome 13×13 mark whose shape identifies the media type (square = photo, circle = video,
/// rounded triangle = sent) and whose fill indicates whether it is new/unseen vs seen.
struct OnceMarkIcon: View {
    enum ShapeKind: Equatable {
        case photo
        case video
        case sent
    }

    let shape: ShapeKind
    let filled: Bool

    var body: some View {
        Group {
            switch shape {
            case .photo:
                let rect = RoundedRectangle(cornerRadius: Metric.statusMark / 5, style: .continuous)
                if filled { rect.fill() } else { rect.strokeBorder(lineWidth: Metric.selectionOutline) }
            case .video:
                if filled { Circle().fill() } else { Circle().strokeBorder(lineWidth: Metric.selectionOutline) }
            case .sent:
                let triangle = SentTriangleShape()
                let stroke = StrokeStyle(lineWidth: Metric.selectionOutline, lineCap: .round, lineJoin: .round)
                if filled {
                    triangle.fill().overlay(triangle.stroke(style: stroke))
                } else {
                    triangle.stroke(style: stroke)
                }
            }
        }
        .frame(width: Metric.statusMark, height: Metric.statusMark)
        .accessibilityHidden(true)
    }
}

private struct SentTriangleShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let sx = rect.width / Metric.statusMark
        let sy = rect.height / Metric.statusMark
        path.move(to: CGPoint(x: 3 * sx, y: 2.2 * sy))
        path.addLine(to: CGPoint(x: 11 * sx, y: 6.5 * sy))
        path.addLine(to: CGPoint(x: 3 * sx, y: 10.8 * sy))
        path.closeSubpath()
        return path
    }
}

extension OnceMarkIcon {
    init(lastOnce: LastOncePreview.Kind) {
        switch lastOnce {
        case .incomingNewPhoto:
            self.init(shape: .photo, filled: true)
        case .incomingNewVideo:
            self.init(shape: .video, filled: true)
        case .incomingOpenedPhoto:
            self.init(shape: .photo, filled: false)
        case .incomingOpenedVideo:
            self.init(shape: .video, filled: false)
        case .outgoingDelivered:
            self.init(shape: .sent, filled: true)
        case .outgoingOpened:
            self.init(shape: .sent, filled: false)
        }
    }
}

// MARK: - Chat bubble & saved square & inline notices

/// Renders an open-once photo or video in a chat: accent pill while new, quiet raised/glass pill
/// after opening/replaying/expiring, retry state when failed, or 54% width square when saved in chat.
struct OnceBubbleView: View {
    let message: ChatMessage
    let model: ChatModel
    let saverName: String
    var opening = false
    let onOpen: () -> Void
    let onRetry: () -> Void
    let onUnsave: () -> Void
    let onDoubleTap: () -> Void

    var body: some View {
        if message.isSavedOnce {
            OnceSavedSquareView(
                message: message,
                model: model,
                saverName: saverName,
                onOpen: onOpen,
                onUnsave: onUnsave,
                onDoubleTap: onDoubleTap
            )
        } else {
            pill
        }
    }

    @ViewBuilder private var pill: some View {
        let theme = Theme.current
        let presentation = self.presentation
        let shape = RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
        let row = HStack(spacing: Space.s2) {
            if presentation.failedOffline {
                Image(systemName: "wifi.slash")
                    .font(Typeface.callout)
                    .foregroundStyle(theme.danger.color)
            } else if presentation.isNewAccent {
                Image(systemName: "timer").font(Typeface.callout).foregroundStyle(theme.clay.color)
            } else {
                OnceMarkIcon(shape: presentation.mark, filled: presentation.filled)
                    .foregroundStyle(presentation.markColor)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(presentation.title)
                    .font(presentation.isNewAccent ? Typeface.tileRow : Typeface.callout.weight(.semibold))
                    .foregroundStyle(presentation.titleColor)
                if !presentation.subtitle.isEmpty {
                    Text(presentation.subtitle)
                        .font(Typeface.micro)
                        .foregroundStyle(presentation.subtitleColor)
                }
            }
            if opening {
                ProgressView()
                    .scaleEffect(0.8)
                    .tint(presentation.titleColor)
            }
        }
        .padding(.horizontal, Space.s3)
        .padding(.vertical, Space.s2)
        .opacity(opening ? 0.75 : 1)

        if let tapAction = presentation.action {
            Button(action: tapAction) {
                pillSurface(row, presentation: presentation, shape: shape)
            }
            .buttonStyle(SoftPress())
            .accessibilityLabel("\(presentation.title). \(presentation.subtitle)")
        } else {
            pillSurface(row, presentation: presentation, shape: shape)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(presentation.title). \(presentation.subtitle)")
        }
    }

    @ViewBuilder
    private func pillSurface(_ content: some View, presentation: Presentation, shape: RoundedRectangle) -> some View {
        let theme = Theme.current
        if presentation.isNewAccent || presentation.isRaised {
            content.neumorphic(.raised, in: shape)
        } else {
            content.background(theme.highlight.color, in: shape)
        }
    }

    private struct Presentation {
        let mark: OnceMarkIcon.ShapeKind
        let filled: Bool
        let markColor: Color
        let title: String
        let titleColor: Color
        let subtitle: String
        let subtitleColor: Color
        let isNewAccent: Bool
        let isRaised: Bool
        let failedOffline: Bool
        let action: (() -> Void)?
    }

    private var presentation: Presentation {
        let theme = Theme.current
        let kindLabel = message.isVideo ? "Video" : "Photo"

        if message.isOwn {
            switch model.senderStatus(for: message) {
            case .sending:
                return Presentation(
                    mark: .sent, filled: false, markColor: theme.textSecondary.color,
                    title: kindLabel, titleColor: theme.textPrimary.color,
                    subtitle: "Sending…", subtitleColor: theme.textSecondary.color,
                    isNewAccent: false, isRaised: true, failedOffline: false, action: nil
                )
            case .failed(let canRetry):
                return Presentation(
                    mark: .sent, filled: false, markColor: theme.danger.color,
                    title: "\(kindLabel) didn't send", titleColor: theme.textPrimary.color,
                    subtitle: canRetry ? "You're offline · tap to try again" : "Couldn't send",
                    subtitleColor: theme.textSecondary.color,
                    isNewAccent: false, isRaised: true, failedOffline: true,
                    action: canRetry ? onRetry : nil
                )
            case .delivered(let date):
                return Presentation(
                    mark: .sent, filled: true, markColor: theme.accent.color,
                    title: kindLabel, titleColor: theme.textPrimary.color,
                    subtitle: "Delivered \(MessagesTime.short(date))",
                    subtitleColor: theme.textSecondary.color,
                    isNewAccent: false, isRaised: true, failedOffline: false, action: nil
                )
            case .opened(let date):
                return Presentation(
                    mark: .sent, filled: false, markColor: theme.textSecondary.color,
                    title: kindLabel, titleColor: theme.textPrimary.color,
                    subtitle: "Opened \(MessagesTime.short(date))",
                    subtitleColor: theme.textSecondary.color,
                    isNewAccent: false, isRaised: false, failedOffline: false, action: nil
                )
            case .replayed(let date):
                return Presentation(
                    mark: .sent, filled: false, markColor: theme.textSecondary.color,
                    title: kindLabel, titleColor: theme.textPrimary.color,
                    subtitle: "Opened \(MessagesTime.short(date)) · replayed",
                    subtitleColor: theme.textSecondary.color,
                    isNewAccent: false, isRaised: false, failedOffline: false, action: nil
                )
            case .expired:
                return Presentation(
                    mark: .sent, filled: false, markColor: theme.textTertiary.color,
                    title: kindLabel, titleColor: theme.textSecondary.color,
                    subtitle: "Expired before it was opened",
                    subtitleColor: theme.textSecondary.color,
                    isNewAccent: false, isRaised: false, failedOffline: false, action: nil
                )
            }
        }

        let mediaMark: OnceMarkIcon.ShapeKind = message.isVideo ? .video : .photo
        if opening {
            return Presentation(
                mark: mediaMark, filled: true, markColor: theme.textPrimary.color,
                title: kindLabel, titleColor: theme.textPrimary.color,
                subtitle: "Loading…", subtitleColor: theme.textSecondary.color,
                isNewAccent: false, isRaised: false, failedOffline: false, action: nil
            )
        }
        if !message.decrypted {
            return Presentation(
                mark: mediaMark, filled: true, markColor: theme.textSecondary.color,
                title: kindLabel, titleColor: theme.textSecondary.color,
                subtitle: LockedMessage.placeholder(isOwn: false), subtitleColor: theme.textSecondary.color,
                isNewAccent: false, isRaised: false, failedOffline: false, action: nil
            )
        }

        let status = model.receiverStatus(for: message)
        switch status {
        case .unopened:
            return Presentation(
                mark: mediaMark, filled: true, markColor: theme.clay.color,
                title: "Open-once \(kindLabel.lowercased())", titleColor: theme.textPrimary.color,
                subtitle: "", subtitleColor: theme.textSecondary.color,
                isNewAccent: true, isRaised: false, failedOffline: false, action: onOpen
            )
        case .canReplay:
            return Presentation(
                mark: mediaMark, filled: false, markColor: theme.textSecondary.color,
                title: kindLabel, titleColor: theme.textPrimary.color,
                subtitle: "Opened · tap to replay once",
                subtitleColor: theme.textSecondary.color,
                isNewAccent: false, isRaised: true, failedOffline: false, action: onOpen
            )
        case .gone, .replayed:
            return Presentation(
                mark: mediaMark, filled: false, markColor: theme.textTertiary.color,
                title: kindLabel, titleColor: theme.textSecondary.color,
                subtitle: status == .gone ? "Opened" : "Opened · replayed",
                subtitleColor: theme.textSecondary.color,
                isNewAccent: false, isRaised: false, failedOffline: false, action: nil
            )
        case .expired:
            return Presentation(
                mark: mediaMark, filled: false, markColor: theme.textTertiary.color,
                title: kindLabel, titleColor: theme.textSecondary.color,
                subtitle: "Expired before it was opened",
                subtitleColor: theme.textSecondary.color,
                isNewAccent: false, isRaised: false, failedOffline: false, action: nil
            )
        }
    }
}

/// An open-once photo or video promoted via "Save in chat": 1:1 square at 54% width with a
/// "Saved by" badge in the lower-left corner. Either person can remove it later.
struct OnceSavedSquareView: View {
    let message: ChatMessage
    let model: ChatModel
    let saverName: String
    let onOpen: () -> Void
    let onUnsave: () -> Void
    let onDoubleTap: () -> Void
    @State private var data: Data?
    @State private var loaded = false

    private var savedByYou: Bool {
        guard let saver = message.savedBy else { return false }
        return saver == model.ownUserID || saver == "you"
    }

    var body: some View {
        let theme = Theme.current
        let shape = RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
        let label = savedByYou ? "Saved by you" : "Saved by \(saverName)"

        ZStack(alignment: .bottomLeading) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let data {
                        OpenedImage(data: data)
                    } else {
                        theme.highlight.color
                            .overlay {
                                if !loaded {
                                    ProgressView()
                                        .tint(theme.textSecondary.color)
                                } else {
                                    Image(systemName: message.isVideo ? "video.fill" : "photo")
                                        .foregroundStyle(theme.textSecondary.color)
                                }
                            }
                    }
                }
                .clipped()

            if message.isVideo {
                Image(systemName: "play.fill")
                    .font(Typeface.title)
                    .foregroundStyle(PhotoOverlay.ink.color)
                    .padding(Space.s3)
                    .background(PhotoOverlay.bottomFade.color, in: Circle())
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            HStack(spacing: Space.s1) {
                Image(systemName: "bookmark.fill")
                    .font(Typeface.micro.weight(.medium))
                Text(label)
                    .font(Typeface.micro.weight(.medium))
            }
            .foregroundStyle(PhotoOverlay.ink.color)
            .padding(.horizontal, Space.s2)
            .padding(.vertical, Space.s1)
            .background(.ultraThinMaterial, in: Capsule())
            .background(PhotoOverlay.chip.color, in: Capsule())
            .environment(\.colorScheme, .dark)
            .padding(Space.s2)
        }
        .clipShape(shape)
        .containerRelativeFrame(.horizontal) { width, _ in max(Space.s8 * 2 + Space.s3, width * 0.54) }
        .neumorphic(.subtle, in: shape)
        .contentShape(shape)
        .onTapGesture(count: 2, perform: onDoubleTap)
        .onTapGesture(perform: onOpen)
        .contextMenu {
            Button("Remove from chat", systemImage: "bookmark.slash", action: onUnsave)
            if message.canDelete {
                Button("Delete for everyone", systemImage: "trash", role: .destructive) {
                    Task { await model.delete(message) }
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(message.isVideo ? "Video" : "Photo"), \(label)")
        .task(id: "\(message.id)-\(message.savedBy ?? "")") {
            data = await model.photo(message, thumbnail: true)
            if data == nil {
                data = await model.photo(message, thumbnail: false)
            }
            loaded = true
        }
    }
}

/// Quiet inline notice line inside the conversation (e.g., "Jules took a screenshot", "You saved Rowan's photo").
struct OnceNoticeRow: View {
    let message: ChatMessage
    let kind: ChatMessage.OnceNoticeKind
    let actorName: String
    let targetName: String

    var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s2) {
            switch kind {
            case .screenshot:
                Image(systemName: "camera.viewfinder")
                    .font(Typeface.tileDetail)
                Text(message.isOwn ? "You took a screenshot" : "\(actorName) took a screenshot")
                    .font(Typeface.caption)
            case .saved(let media, _):
                let what = media == .video ? "video" : "photo"
                Image(systemName: "bookmark")
                    .font(Typeface.tileDetail)
                Text(message.isOwn ? "You saved \(targetName)'s \(what)" : "\(actorName) saved your \(what)")
                    .font(Typeface.caption)
            case .beforeYouJoined:
                Image(systemName: "lock")
                    .font(Typeface.tileDetail)
                Text(LockedMessage.beforeYouJoined)
                    .font(Typeface.caption)
            }
        }
        .foregroundStyle(theme.textSecondary.color)
        .frame(maxWidth: .infinity)
        .padding(.vertical, Space.s1)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Full-screen opening viewer (Screen 5)

struct OnceFullscreenViewer: View {
    let message: ChatMessage
    let model: ChatModel
    let senderName: String
    let senderPhoto: Data?
    let onReplyText: (ChatMessage) -> Void
    let onReplyCamera: () -> Void
    let onClose: () -> Void

    @State private var media: OnceOpenedMedia?
    @State private var videoPlayer: MoviePlayer?
    @State private var failed = false
    @State private var savedHere = false
    @State private var startedAt: Date?
    @State private var dragOffset: CGFloat = 0
    @State private var dismissed = false

    private var duration: Double {
        Double(max(message.onceSeconds, 1))
    }

    var body: some View {
        ZStack {
            PhotoOverlay.backdrop.color.ignoresSafeArea()

            mediaStage
                .offset(y: max(0, dragOffset))
                .opacity(dragOffset > 0 ? max(0.35, 1 - Double(dragOffset / (Space.s8 * 4 + Space.s5))) : 1)

            VStack(spacing: Space.s2) {
                topChrome
                Spacer()
                if let caption = message.caption, !caption.isEmpty, media != nil {
                    Text(caption)
                        .font(Typeface.callout)
                        .foregroundStyle(PhotoOverlay.ink.color)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, Space.s4)
                        .padding(.vertical, Space.s2)
                        .frame(maxWidth: .infinity)
                        .background(PhotoOverlay.bottomFade.color)
                }
                bottomChrome
            }
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s3)
            .padding(.bottom, Space.s5)
        }
        .environment(\.colorScheme, .dark)
        .gesture(
            DragGesture()
                .onChanged { value in
                    if value.translation.height > 0 { dragOffset = value.translation.height }
                }
                .onEnded { value in
                    if value.translation.height > Space.s8 + Space.s4 || value.predictedEndTranslation.height > Space.s8 * 3 + Space.s2 {
                        dismissViewer()
                    } else {
                        withMotion(Motion.snappy) { dragOffset = 0 }
                    }
                }
        )
        #if os(iOS)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.userDidTakeScreenshotNotification)) { _ in
            Task { await model.markScreenshot(on: message) }
        }
        #endif
        .task {
            savedHere = message.isSavedOnce
            guard let loaded = await model.openOnce(message) else {
                failed = true
                return
            }
            if Task.isCancelled || dismissed {
                let videoURL: URL? = if case .video(let url) = loaded { url } else { nil }
                model.finishOnceViewing(message, videoURL: videoURL)
                return
            }
            media = loaded
            if case .video(let url) = loaded {
                let movie = MoviePlayer(url: url, loops: true), player = movie.player
                videoPlayer = movie
                movie.play()
                // The seconds count from the first frame, not from a black screen.
                for _ in 0..<100 where player.currentItem?.status != .failed && player.currentTime() <= .zero {
                    try? await Task.sleep(for: .milliseconds(50))
                    guard !Task.isCancelled, !dismissed else { return }
                }
            }
            startedAt = Date()
        }
        .task(id: startedAt) {
            guard startedAt != nil else { return }
            try? await Task.sleep(for: .seconds(duration))
            if !Task.isCancelled {
                dismissViewer()
            }
        }
        .onDisappear {
            cleanup()
        }
    }

    @ViewBuilder private var mediaStage: some View {
        switch media {
        case .photo(let data):
            OpenedImage(data: data)
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .video:
            if let videoPlayer {
                PlayerSurface(player: videoPlayer.player)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            } else {
                ProgressView().tint(PhotoOverlay.ink.color)
            }
        case nil:
            if failed {
                VStack(spacing: Space.s3) {
                    Image(systemName: "eye.slash")
                        .font(Typeface.headline)
                        .foregroundStyle(PhotoOverlay.secondaryInk.color)
                    Text(model.notice ?? "Couldn't open.")
                        .font(Typeface.body)
                        .foregroundStyle(PhotoOverlay.secondaryInk.color)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, Space.s5)
                }
            } else {
                ProgressView("Opening…")
                    .tint(PhotoOverlay.ink.color)
                    .foregroundStyle(PhotoOverlay.secondaryInk.color)
            }
        }
    }

    private var topChrome: some View {
        VStack(spacing: Space.s3) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(PhotoOverlay.secondaryInk.color)
                        .overlay { Capsule().fill(PhotoOverlay.bottomFade.color) }
                    if let startedAt {
                        TimelineView(.animation) { context in
                            let elapsed = context.date.timeIntervalSince(startedAt)
                            let remaining = max(0, min(1, 1 - elapsed / duration))
                            Capsule()
                                .fill(PhotoOverlay.ink.color)
                                .frame(width: geo.size.width * remaining)
                        }
                    }
                }
            }
            .frame(height: Space.s1 - Space.hairline)

            HStack(spacing: Space.s2) {
                HStack(spacing: Space.s2) {
                    PersonFace(photo: senderPhoto, name: senderName, diameter: Space.s6)
                    VStack(alignment: .leading, spacing: Space.hairline) {
                        Text(senderName)
                            .font(Typeface.callout.weight(.semibold))
                            .foregroundStyle(PhotoOverlay.ink.color)
                            .lineLimit(1)
                        Text("\(MessagesTime.short(message.time)) · \(message.onceSeconds) s")
                            .font(Typeface.micro)
                            .foregroundStyle(PhotoOverlay.secondaryInk.color)
                    }
                }
                .padding(.leading, Space.s1)
                .padding(.trailing, Space.s4)
                .frame(minHeight: Metric.headerButton - Space.s1)
                .background(.ultraThinMaterial, in: Capsule())
                .background(PhotoOverlay.chip.color, in: Capsule())
                Spacer()
                Button { dismissViewer() } label: {
                    Image(systemName: "xmark")
                        .font(Typeface.tileRow.weight(.semibold))
                        .foregroundStyle(PhotoOverlay.ink.color)
                        .fixedIcon()
                        .frame(width: Metric.headerButton - Space.s1, height: Metric.headerButton - Space.s1)
                        .background(.ultraThinMaterial, in: Circle())
                        .background(PhotoOverlay.chip.color, in: Circle())
                }
                .accessibilityLabel("Close")
            }
        }
    }

    @ViewBuilder private var bottomChrome: some View {
        if media != nil {
            VStack(spacing: Space.s2) {
                Button {
                    Task {
                        if await model.saveOnce(message) {
                            savedHere = true
                        }
                    }
                } label: {
                    Label(savedHere ? "Saved" : "Save in chat", systemImage: savedHere ? "bookmark.fill" : "bookmark")
                        .font(Typeface.caption.weight(.medium))
                        .foregroundStyle(PhotoOverlay.ink.color)
                        .padding(.horizontal, Space.s4)
                        .frame(minHeight: Metric.headerButton - Space.s1)
                        .background(.ultraThinMaterial, in: Capsule())
                        .background(PhotoOverlay.chip.color, in: Capsule())
                }
                .disabled(savedHere)

                HStack(spacing: Space.s2) {
                    Button {
                        dismissViewer { onReplyText(message) }
                    } label: {
                        Text("Reply to \(senderName)")
                            .font(Typeface.tileRow)
                            .foregroundStyle(PhotoOverlay.secondaryInk.color)
                            .lineLimit(1)
                            .padding(.horizontal, Space.s4)
                            .frame(maxWidth: .infinity, minHeight: Metric.headerButton - Space.s1, alignment: .leading)
                            .background(.ultraThinMaterial, in: Capsule())
                            .background(PhotoOverlay.chip.color, in: Capsule())
                    }

                    Button {
                        dismissViewer { onReplyCamera() }
                    } label: {
                        Image(systemName: "camera.fill")
                            .font(Typeface.callout)
                            .foregroundStyle(PhotoOverlay.ink.color)
                            .fixedIcon()
                            .frame(width: Metric.headerButton - Space.s1, height: Metric.headerButton - Space.s1)
                            .background(.ultraThinMaterial, in: Circle())
                            .background(PhotoOverlay.chip.color, in: Circle())
                    }
                    .accessibilityLabel("Reply with camera")
                }
            }
        }
    }

    private func dismissViewer(then after: (() -> Void)? = nil) {
        guard !dismissed else { return }
        dismissed = true
        cleanup()
        onClose()
        after?()
    }

    private func cleanup() {
        videoPlayer?.stop()
        videoPlayer = nil
        let videoURL: URL? = if case .video(let url) = media { url } else { nil }
        model.finishOnceViewing(message, videoURL: videoURL)
        media = nil
    }
}

// MARK: - Before Sending & Recipient Picker (Screens 4 & 7)

enum OnceComposePayload: Identifiable {
    case photo(id: UUID = UUID(), data: Data)
    case video(id: UUID = UUID(), url: URL)

    var id: UUID {
        switch self {
        case .photo(let id, _): id
        case .video(let id, _): id
        }
    }

    var isVideo: Bool {
        if case .video = self { true } else { false }
    }
}

/// Six pen colors and two stroke widths matching the shared markup bar (GAP-55).
enum OncePenPalette {
    static let colors: [(name: String, color: Color)] = [
        ("White", .white),
        ("Black", .black),
        ("Red", Color(red: 0.90, green: 0.27, blue: 0.25)),
        ("Amber", Color(red: 0.95, green: 0.67, blue: 0.16)),
        ("Green", Color(red: 0.24, green: 0.72, blue: 0.42)),
        ("Blue", Color(red: 0.24, green: 0.56, blue: 0.95)),
    ]
    static let widths: [CGFloat] = [Space.s1, Space.s2]
}

private struct DrawingStroke: Identifiable {
    let id = UUID()
    var points: [CGPoint]
    let color: Color
    var width: CGFloat = Space.s1
}

/// Screen 4 ("Before sending"): review photo/video, add caption or draw, choose "Opens once"
/// (default) vs "Keep in chat", timer duration (10 s default), and target chat(s) excluding channels.
struct OnceComposeSheet: View {
    let payload: OnceComposePayload
    let messages: MessagesModel
    /// Empty when started from Messages More -> Camera; prefilled when started from a chat or row.
    @State var recipients: [String]
    /// Who each chat was with when it was picked.
    @State var people: [String: String] = [:]
    let onSent: ([String]) -> Void
    let onCancel: () -> Void

    @State private var viewOnce = true
    @State private var duration = ViewOnce.defaultDurationSeconds
    @State private var caption = ""
    @State private var editingCaption = false
    @State private var drawing = false
    @State private var penColor: Color = .white
    @State private var penWidth: CGFloat = OncePenPalette.widths[0]
    @State private var strokes: [DrawingStroke] = []
    @State private var activeStroke: [CGPoint] = []
    @State private var canvasSize: CGSize = .zero
    @State private var pickingRecipients = false
    @State private var sending = false
    @State private var previewPlayer: MoviePlayer?
    @State private var showingEncryptionNote = false
    @Environment(\.colorScheme) private var colorScheme

    private var eligibleChats: [ChatSummary] {
        messages.chats.filter { !$0.isChannel }
    }

    private var recipientLabel: String {
        let names = recipients.compactMap { id in
            eligibleChats.first(where: { $0.id == id }).map { messages.people.title(of: $0) }
        }
        if names.isEmpty { return "Choose recipient" }
        if names.count == 1 { return names[0] }
        return "\(names[0]) +\(names.count - 1)"
    }

    var body: some View {
        ZStack {
            PhotoOverlay.backdrop.color.ignoresSafeArea()

            stagePreview
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(spacing: Space.s2) {
                topBar
                Spacer()
                if editingCaption || !caption.isEmpty {
                    captionBar
                }
                if drawing && !payload.isVideo {
                    drawingToolbar
                }
                if payload.isVideo && viewOnce {
                    Text("Up to \(Int(VideoPrep.onceLongest)) s")
                        .font(Typeface.micro)
                        .foregroundStyle(PhotoOverlay.secondaryInk.color)
                        .padding(.horizontal, Space.s2)
                        .padding(.vertical, Space.s1)
                        .background(.ultraThinMaterial, in: Capsule())
                        .background(PhotoOverlay.chip.color, in: Capsule())
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                bottomControls
            }
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s3)
            .padding(.bottom, Space.s4)
        }
        .environment(\.colorScheme, .dark)
        .onChange(of: recipients, initial: true) { _, ids in
            people = messages.people(in: ids).merging(people.filter { ids.contains($0.key) }) { _, picked in picked }
        }
        .sheet(isPresented: $pickingRecipients) {
            OnceSendToSheet(
                messages: messages,
                selected: $recipients,
                viewOnce: viewOnce,
                duration: duration,
                sending: sending
            ) {
                pickingRecipients = false
                Task { await sendNow() }
            }
            .environment(\.colorScheme, colorScheme)
        }
        .alert("End-to-end encrypted", isPresented: $showingEncryptionNote) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(ViewOnce.explanation)
        }
        .task {
            if case .video(_, let url) = payload {
                let player = MoviePlayer(url: url, sound: false, loops: true)
                previewPlayer = player
                player.play()
            }
        }
        .onDisappear {
            previewPlayer?.stop()
            previewPlayer = nil
        }
    }

    @ViewBuilder private var stagePreview: some View {
        switch payload {
        case .photo(_, let data):
            GeometryReader { geo in
                ZStack {
                    OpenedImage(data: data)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: geo.size.width, height: geo.size.height)

                    Canvas { context, _ in
                        for stroke in strokes {
                            draw(points: stroke.points, color: stroke.color, width: stroke.width, in: &context)
                        }
                        if !activeStroke.isEmpty {
                            draw(points: activeStroke, color: penColor, width: penWidth, in: &context)
                        }
                    }
                    .allowsHitTesting(drawing)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                guard drawing else { return }
                                canvasSize = geo.size
                                activeStroke.append(value.location)
                            }
                            .onEnded { _ in
                                guard drawing, !activeStroke.isEmpty else { return }
                                strokes.append(DrawingStroke(points: activeStroke, color: penColor, width: penWidth))
                                activeStroke = []
                            }
                    )
                }
            }
        case .video:
            if let previewPlayer {
                PlayerSurface(player: previewPlayer.player)
                    .allowsHitTesting(false)
            } else {
                ProgressView().tint(PhotoOverlay.ink.color)
            }
        }
    }

    private var drawingToolbar: some View {
        HStack(spacing: Space.s2) {
            ForEach(OncePenPalette.colors, id: \.name) { entry in
                Button {
                    penColor = entry.color
                } label: {
                    Circle()
                        .fill(entry.color)
                        .frame(width: 24, height: 24)
                        .overlay(
                            Circle()
                                .stroke(penColor == entry.color ? Color.white : Color.white.opacity(0.35), lineWidth: penColor == entry.color ? 2.5 : 1)
                        )
                }
                .accessibilityLabel("\(entry.name) pen")
            }
            Divider().frame(height: 20).overlay(Color.white.opacity(0.3))
            ForEach(Array(OncePenPalette.widths.enumerated()), id: \.offset) { idx, width in
                Button {
                    penWidth = width
                } label: {
                    Circle()
                        .fill(penWidth == width ? Color.white : Color.white.opacity(0.45))
                        .frame(width: idx == 0 ? 8 : 14, height: idx == 0 ? 8 : 14)
                        .frame(width: 24, height: 24)
                }
                .accessibilityLabel(idx == 0 ? "Thin line" : "Thick line")
            }
            Spacer(minLength: 0)
            Button {
                if !strokes.isEmpty { strokes.removeLast() }
            } label: {
                Image(systemName: "arrow.uturn.backward")
                    .font(Typeface.callout.weight(.semibold))
                    .foregroundStyle(strokes.isEmpty ? Color.white.opacity(0.35) : Color.white)
                    .frame(width: 28, height: 28)
            }
            .disabled(strokes.isEmpty)
            .accessibilityLabel("Undo stroke")
        }
        .padding(.horizontal, Space.s3)
        .padding(.vertical, Space.s2)
        .background(.ultraThinMaterial, in: Capsule())
        .background(PhotoOverlay.chip.color, in: Capsule())
    }

    private func draw(points: [CGPoint], color: Color, width: CGFloat = Space.s1, in context: inout GraphicsContext) {
        guard points.count > 1 else { return }
        var path = Path()
        path.addLines(points)
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }

    private var topBar: some View {
        HStack(spacing: Space.s2) {
            Button {
                if case .video(_, let url) = payload { VideoFiles.remove(url) }
                onCancel()
            } label: {
                Image(systemName: "xmark")
                    .font(Typeface.tileRow.weight(.semibold))
                    .foregroundStyle(PhotoOverlay.ink.color)
                    .fixedIcon()
                    .frame(width: Metric.headerButton - Space.s1, height: Metric.headerButton - Space.s1)
                    .background(.ultraThinMaterial, in: Circle())
                    .background(PhotoOverlay.chip.color, in: Circle())
            }
            .accessibilityLabel("Discard")

            Spacer()

            if !payload.isVideo {
                Button {
                    if !strokes.isEmpty && drawing {
                        drawing = false
                    } else {
                        drawing.toggle()
                    }
                } label: {
                    Image(systemName: drawing ? "checkmark" : "pencil.tip")
                        .font(Typeface.tileRow.weight(.medium))
                        .foregroundStyle(PhotoOverlay.ink.color)
                        .fixedIcon()
                        .frame(width: Metric.headerButton - Space.s1, height: Metric.headerButton - Space.s1)
                        .background(.ultraThinMaterial, in: Circle())
                        .background(drawing ? PhotoOverlay.bottomFade.color : PhotoOverlay.chip.color, in: Circle())
                }
                .accessibilityLabel(drawing ? "Finish drawing" : "Draw")
            }

            Button {
                editingCaption.toggle()
            } label: {
                Text("T")
                    .font(Typeface.callout.weight(.semibold))
                    .foregroundStyle(PhotoOverlay.ink.color)
                    .frame(width: Metric.headerButton - Space.s1, height: Metric.headerButton - Space.s1)
                    .background(.ultraThinMaterial, in: Circle())
                    .background(editingCaption ? PhotoOverlay.bottomFade.color : PhotoOverlay.chip.color, in: Circle())
            }
            .accessibilityLabel("Add caption")
        }
    }

    private var captionBar: some View {
        TextField("Add a caption…", text: $caption, prompt: Text("Add a caption…").foregroundStyle(PhotoOverlay.secondaryInk.color))
            .font(Typeface.callout)
            .foregroundStyle(PhotoOverlay.ink.color)
            .multilineTextAlignment(.center)
            .padding(.horizontal, Space.s4)
            .padding(.vertical, Space.s2)
            .background(PhotoOverlay.bottomFade.color, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
            .padding(.bottom, Space.s3)
    }

    private var bottomControls: some View {
        VStack(spacing: Space.s2) {
            HStack(spacing: Space.s2) {
                HStack(spacing: Space.hairline) {
                    modeButton("Opens once", once: true)
                    modeButton("Keep in chat", once: false)
                }
                .padding(Space.s1)
                .background(.ultraThinMaterial, in: Capsule())
                .background(PhotoOverlay.chip.color, in: Capsule())

                if viewOnce {
                    Menu {
                        ForEach(ViewOnce.durationChoices, id: \.self) { choice in
                            Button("\(choice) s") { duration = choice }
                        }
                    } label: {
                        Label("\(duration) s", systemImage: "timer")
                            .font(Typeface.caption.weight(.medium))
                            .foregroundStyle(PhotoOverlay.ink.color)
                            .fixedSize()
                            .padding(.horizontal, Space.s3)
                            .frame(minHeight: Metric.headerButton - Space.s2)
                            .background(.ultraThinMaterial, in: Capsule())
                            .background(PhotoOverlay.chip.color, in: Capsule())
                    }
                }
            }

            HStack(spacing: Space.s2) {
                Button { showingEncryptionNote = true } label: {
                    Label("Encrypted", systemImage: "lock.fill")
                        .font(Typeface.caption.weight(.medium))
                        .foregroundStyle(PhotoOverlay.ink.color)
                        .fixedSize()
                        .padding(.horizontal, Space.s3)
                        .frame(minHeight: Metric.headerButton)
                        .background(.ultraThinMaterial, in: Capsule())
                        .background(PhotoOverlay.chip.color, in: Capsule())
                }

                HStack(spacing: Space.s1) {
                    if sending {
                        ProgressView()
                            .tint(PhotoOverlay.backdrop.color)
                            .frame(maxWidth: .infinity)
                    } else if recipients.isEmpty {
                        Button { pickingRecipients = true } label: {
                            Text("Choose who")
                                .frame(maxWidth: .infinity, minHeight: Metric.headerButton)
                        }
                    } else {
                        Button { Task { await sendNow() } } label: {
                            Text("Send to")
                                .fixedSize()
                                .frame(maxWidth: .infinity, minHeight: Metric.headerButton, alignment: .trailing)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Send to \(recipientLabel)")

                        Button { pickingRecipients = true } label: {
                            Text(recipientLabel)
                                .lineLimit(1)
                                .frame(minHeight: Metric.headerButton)
                        }
                        // The name gets the room first; "Send to" and the arrow share what's left, so it stays centred.
                        .layoutPriority(1)
                        .accessibilityLabel("Choose recipients, \(recipientLabel) selected")

                        Button { Task { await sendNow() } } label: {
                            Image(systemName: "arrow.up")
                                .frame(minWidth: Space.s5, maxWidth: .infinity, minHeight: Metric.headerButton, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Send")
                    }
                }
                .font(Typeface.caption.weight(.semibold))
                .foregroundStyle(PhotoOverlay.backdrop.color)
                .buttonStyle(.plain)
                .padding(.horizontal, Space.s2)
                .frame(maxWidth: .infinity, minHeight: Metric.headerButton)
                .background(PhotoOverlay.ink.color, in: Capsule())
            }
        }
    }

    private func modeButton(_ title: String, once: Bool) -> some View {
        let selected = viewOnce == once
        return Button { viewOnce = once } label: {
            Text(title)
                .font(Typeface.caption.weight(.medium))
                .multilineTextAlignment(.center)
                .foregroundStyle(selected ? PhotoOverlay.backdrop.color : PhotoOverlay.secondaryInk.color)
                .padding(.vertical, Space.s1)
                .frame(maxWidth: .infinity)
                .background {
                    if selected { Capsule().fill(PhotoOverlay.ink.color) }
                }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func sendNow() async {
        guard !sending, !recipients.isEmpty else { return }
        sending = true
        defer { sending = false }

        let targets = recipients.filter { id in eligibleChats.contains(where: { $0.id == id }) }
        guard !targets.isEmpty else { return }

        switch payload {
        case .photo(_, let data):
            let flattened = rasterizeDrawingIfNeeded(data)
            let sent = await messages.sendOnceBatch(
                photo: flattened,
                to: targets,
                pickedFor: people,
                viewOnce: viewOnce,
                seconds: duration,
                caption: caption
            )
            if !sent.isEmpty { onSent(sent) }
        case .video(_, let url):
            let sent = await messages.sendOnceBatch(
                videoURL: url,
                to: targets,
                pickedFor: people,
                viewOnce: viewOnce,
                seconds: duration,
                caption: caption
            )
            if !sent.isEmpty { onSent(sent) }
        }
    }

    private func rasterizeDrawingIfNeeded(_ data: Data) -> Data {
        guard !strokes.isEmpty else { return data }
        #if canImport(UIKit)
        guard let image = UIImage(data: data), canvasSize.width > 0, canvasSize.height > 0 else { return data }
        let renderer = UIGraphicsImageRenderer(size: image.size)
        let combined = renderer.image { ctx in
            image.draw(in: CGRect(origin: .zero, size: image.size))
            let fitScale = min(canvasSize.width / image.size.width, canvasSize.height / image.size.height)
            let drawnSize = CGSize(width: image.size.width * fitScale, height: image.size.height * fitScale)
            let origin = CGPoint(
                x: (canvasSize.width - drawnSize.width) / 2,
                y: (canvasSize.height - drawnSize.height) / 2
            )
            let cg = ctx.cgContext
            cg.setStrokeColor(UIColor(PhotoOverlay.ink.color).cgColor)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            cg.setLineWidth(Space.s1 / max(fitScale, 0.01))
            for stroke in strokes where stroke.points.count > 1 {
                let mapped = stroke.points.map {
                    CGPoint(
                        x: ($0.x - origin.x) / max(fitScale, 0.01),
                        y: ($0.y - origin.y) / max(fitScale, 0.01)
                    )
                }
                cg.beginPath()
                cg.move(to: mapped[0])
                for point in mapped.dropFirst() { cg.addLine(to: point) }
                cg.strokePath()
            }
        }
        return combined.jpegData(compressionQuality: 0.9) ?? data
        #else
        return data
        #endif
    }
}

/// Screen 7 ("Send to"): recent people and groups, excluding broadcast channels completely.
struct OnceSendToSheet: View {
    let messages: MessagesModel
    @Binding var selected: [String]
    let viewOnce: Bool
    let duration: Int
    let sending: Bool
    let onSend: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var filteredChats: [ChatSummary] {
        let picked = Set(messages.chats.filter { selected.contains($0.id) }.compactMap(\.otherPerson))
        let eligible = messages.chats.filter { !$0.isChannel && !$0.isCrowded }.oncePerPerson { chat in
            if let person = chat.otherPerson, picked.contains(person) { return selected.contains(chat.id) }
            return !chat.isEmptied
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return eligible }
        return eligible.filter {
            messages.people.title(of: $0).localizedCaseInsensitiveContains(trimmed)
                || $0.title.localizedCaseInsensitiveContains(trimmed)
        }
    }

    private var summaryLine: String {
        let names = selected.compactMap { id in
            messages.chats.first(where: { $0.id == id && !$0.isChannel }).map { messages.people.title(of: $0) }
        }
        return names.joined(separator: ", ")
    }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    LazyVStack(spacing: Space.s2) {
                        SearchBox("Search people and groups", text: $query)
                            .padding(.bottom, Space.s1)

                        let chats = filteredChats
                        if !chats.isEmpty {
                            SectionLabel("Recent")

                            GlassGroup {
                                ForEach(chats) { chat in
                                    if chat.id != chats.first?.id {
                                        Rectangle()
                                            .fill(theme.textSecondary.color.opacity(Glass.chip))
                                            .frame(height: Space.hairline)
                                            .accessibilityHidden(true)
                                    }
                                    recipientRow(chat, theme: theme)
                                }
                            }
                        }
                    }
                    .padding(Space.s4)
                }

                if !selected.isEmpty {
                    HStack(spacing: Space.s3) {
                        VStack(alignment: .leading, spacing: Metric.selectionOutline) {
                            Text(summaryLine)
                                .font(Typeface.callout.weight(.semibold))
                                .foregroundStyle(theme.textPrimary.color)
                                .lineLimit(1)
                            Text(viewOnce ? "Opens once · \(duration) s" : "Keep in chat")
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                        Spacer()
                        Button(action: onSend) {
                            HStack(spacing: Space.s1) {
                                Text("Send")
                                    .font(Typeface.callout.weight(.semibold))
                                Image(systemName: "arrow.up")
                                    .font(Typeface.caption.weight(.bold))
                            }
                            .foregroundStyle(theme.accentOn.color)
                            .padding(.horizontal, Space.s4)
                            .frame(minHeight: Metric.headerButton - Space.s1)
                            .background(theme.accent.color, in: Capsule())
                        }
                        .disabled(sending)
                    }
                    .padding(.horizontal, Space.s4)
                    .padding(.vertical, Space.s3)
                    .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                    .padding(.horizontal, Space.s4)
                    .padding(.bottom, Space.s2)
                }
            }
            .background(Backdrop())
            .sheetHeader("Send to", close: "Cancel", onClose: { dismiss() })
        }
        .tint(theme.accent.color)
    }

    private func recipientRow(_ chat: ChatSummary, theme: Theme) -> some View {
        let chosen = selected.contains(chat.id)
        let name = messages.people.title(of: chat)
        return Button {
            if chosen {
                selected.removeAll { $0 == chat.id }
            } else {
                selected.append(chat.id)
            }
        } label: {
            HStack(spacing: Space.s3) {
                if let person = chat.otherPerson {
                    PersonFace(photo: messages.people.profile(ofMatrixID: person)?.photo, name: name)
                } else {
                    GroupAvatar(title: chat.title, location: chat.photo, messages: messages)
                }
                VStack(alignment: .leading, spacing: Space.hairline) {
                    Text(name)
                        .font(Typeface.tileRow)
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(1)
                    Text(chat.isGroup ? "Group" : "@\(MessagesUsername.display(chat.otherPerson ?? chat.title))")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                Spacer()
                Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                    .font(Typeface.headline)
                    .foregroundStyle(chosen ? theme.accent.color : theme.textTertiary.color)
                    .fixedIcon()
                    .frame(width: Space.s5, height: Space.s5)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, Space.s2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

import AVKit
import SwiftUI
import TotalityUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// An image from bytes that were opened on this device.
struct OpenedImage: View {
    let data: Data

    var body: some View {
        DownsampledImage(data: data)
    }
}

/// The frame comes from the message. Decoding a still never changes it.
private struct ChatPicture: View {
    let message: ChatMessage
    let model: ChatModel
    var full: CGImage?
    @State private var still: CGImage?
    @State private var failed = false

    var body: some View {
        FadingPicture(full) { image in
            Image(decorative: image, scale: 1).resizable().scaledToFit()
        } placeholder: {
            FadingPicture(still ?? model.cachedStill(message), blur: message.preview?.blur) { image in
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            } placeholder: {
                Theme.current.surface.color
            }
            .overlay {
                if failed && !message.isVideo {
                    Label("Photo didn't open", systemImage: "photo")
                        .font(Typeface.caption)
                        .foregroundStyle(Theme.current.textSecondary.color)
                        .padding(Space.s2)
                        .background(Theme.current.surface.color, in: Capsule())
                }
            }
        }
        .task(id: "\(message.id)|\(message.state == .sent)") {
            guard message.state == .sent, full == nil else { return }
            let image = await model.still(message)
            guard !Task.isCancelled else { return }
            still = image
            failed = image == nil
        }
    }
}

/// A photo in a chat: its small version, opened when it scrolls into view.
struct PhotoBubble: View {
    let message: ChatMessage
    let model: ChatModel
    let onOpen: () -> Void
    var onDoubleTap: (() -> Void)? = nil

    var body: some View {
        Group {
            ChatPicture(message: message, model: model)
                .frame(bubble(ratio: message.mediaRatio))
                .clipShape(RoundedRectangle(cornerRadius: Radius.md))
        }
        .contentShape(Rectangle())
        // The double tap is checked first, so a single tap opens it a moment later.
        .onTapGesture(count: 2) { onDoubleTap?() }
        .onTapGesture(perform: onOpen)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onOpen() }
        .accessibilityLabel(message.isOwn ? "Your photo" : "Photo from \(MessagesUsername.display(message.sender))")
    }
}

/// The photos and videos in a chat, full screen, opened on this device. One that leaves the chat while you're
/// looking, because it was unsent or its time ran out, leaves the viewer too.
struct ChatMediaViewer: View {
    let model: ChatModel
    let name: (ChatMessage) -> String
    let onClose: () -> Void
    @State private var current: String?
    @State private var sharing: SharedPhoto?
    @Environment(\.photoCopySaver) private var photoCopySaver

    init(start: ChatMessage, model: ChatModel, name: @escaping (ChatMessage) -> String, onClose: @escaping () -> Void) {
        self.model = model
        self.name = name
        self.onClose = onClose
        _current = State(initialValue: start.id)
    }

    struct SharedPhoto: Identifiable {
        let id = UUID()
        let file: URL
    }

    /// Open-once photos never join the others, unless they were saved in the chat.
    static func viewable(_ messages: [ChatMessage]) -> [ChatMessage] {
        messages.filter { ($0.isPhoto || $0.isVideo) && $0.state == .sent && $0.decrypted && (!$0.viewOnce || $0.isSavedOnce) }
    }

    private var media: [ChatMessage] { Self.viewable(model.messages) }

    var body: some View {
        let media = media
        let shown = media.first { $0.id == current }
        MediaViewer(
            media.map { ViewedMedia(id: $0.id, title: name($0), detail: $0.time.formatted(date: .abbreviated, time: .shortened), isSealed: true) },
            current: $current, onClose: onClose,
            onShare: shown.flatMap { message in model.canSavePhotoCopy(message) ? { share(message) } : nil }
        ) { item in
            if let message = media.first(where: { $0.id == item.id }) {
                if message.isVideo {
                    ChatVideoPage(message: message, model: model, isCurrent: item.id == current)
                } else {
                    ChatPhotoPage(message: message, model: model, onClose: onClose)
                }
            }
        } controls: { item in
            if let photoCopySaver, let message = media.first(where: { $0.id == item.id }), model.canSavePhotoCopy(message) {
                PhotoCopyControls(state: model.photoCopyStates[message.id]) {
                    Task { await model.savePhotoCopy(message, using: photoCopySaver) }
                }
            }
        }
        .onChange(of: media.map(\.id)) { _, ids in
            if let current, !ids.contains(current) { onClose() }
        }
        #if os(iOS)
        .sheet(item: $sharing) { photo in
            SystemShareSheet(items: [photo.file]) { try? FileManager.default.removeItem(at: photo.file) }
        }
        #endif
    }

    private func share(_ message: ChatMessage) {
        Task {
            guard let data = await model.photoToShare(message) else { return }
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("photo-\(UUID().uuidString).jpg")
            guard (try? data.write(to: file, options: [.atomic, .completeFileProtection])) != nil else { return }
            sharing = SharedPhoto(file: file)
        }
    }
}

/// A photo full size, kept only in memory.
private struct ChatPhotoPage: View {
    let message: ChatMessage
    let model: ChatModel
    let onClose: () -> Void
    @State private var full: CGImage?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        Zoomable(onClose: onClose) {
            if failed {
                EmptyCard("This photo didn’t open", systemImage: "photo") { HeaderPill("Try again") { attempt += 1 } }
                    .padding(.horizontal, Space.s4)
            } else {
                ChatPicture(message: message, model: model, full: full)
                    .aspectRatio(message.mediaRatio, contentMode: .fit)
            }
        }
        .accessibilityLabel("Photo")
        .task(id: attempt) {
            failed = false
            if let data = await model.photo(message, thumbnail: false) {
                let image = await Task.detached(priority: .userInitiated) {
                    PhotoPrep.picture(data, side: PhotoPrep.longestSide)
                }.value
                guard !Task.isCancelled else { return }
                full = image
            }
            failed = full == nil && !Task.isCancelled
        }
    }
}

/// A video opened on this device. Its file is removed as soon as it leaves the screen.
private struct ChatVideoPage: View {
    let message: ChatMessage
    let model: ChatModel
    let isCurrent: Bool
    @Environment(\.mediaBarHeight) private var barHeight
    @State private var file: URL?
    @State private var player: MoviePlayer?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        VStack(spacing: Space.s3) {
            if let player {
                PlayerPicture(player: player.player)
                PlayerBar("Video", player: player.player).padding(.horizontal, Space.s4)
            } else if failed {
                EmptyCard("This video didn’t open", systemImage: "video") { HeaderPill("Try again") { attempt += 1 } }
                    .padding(.horizontal, Space.s4)
            } else {
                ChatPicture(message: message, model: model)
                    .aspectRatio(message.mediaRatio, contentMode: .fit)
            }
        }
        .frame(maxHeight: .infinity)
        // Clear of the close button above and the name below.
        .padding(.top, Space.s8 + Space.s6)
        .padding(.bottom, barHeight - Space.s1)
        .task(id: "\(isCurrent)|\(attempt)") {
            guard isCurrent else { return forget() }
            guard player == nil else { return }
            failed = false
            guard let url = await model.playableVideo(message) else { failed = !Task.isCancelled; return }
            // Closed or swiped past while it was still opening: remove it straight away.
            guard !Task.isCancelled else { try? FileManager.default.removeItem(at: url); return }
            file = url
            let player = MoviePlayer(url: url)
            self.player = player
            player.play()
        }
        .onDisappear(perform: forget)
    }

    private func forget() {
        player?.stop()
        player = nil
        if let file { try? FileManager.default.removeItem(at: file) }
        file = nil
    }
}

/// A short video in a chat: its still, with a play mark and its length.
struct VideoBubble: View {
    let message: ChatMessage
    let model: ChatModel
    let onOpen: () -> Void
    var onDoubleTap: (() -> Void)? = nil
    var body: some View {
        let theme = Theme.current
        Group {
            ZStack {
                ChatPicture(message: message, model: model)
                Image(systemName: "play.circle.fill")
                    .font(Typeface.display)
                    .foregroundStyle(theme.surface.color.opacity(0.9))
                    .shadow(radius: 2)
            }
            .frame(bubble(ratio: message.mediaRatio))
            .clipShape(RoundedRectangle(cornerRadius: Radius.md))
            .overlay(alignment: .bottomTrailing) {
                if case .video(let seconds?) = message.kind {
                    Text(Duration.seconds(seconds.rounded()).formatted(.time(pattern: .minuteSecond)))
                        .font(Typeface.micro)
                        .padding(.horizontal, Space.s2)
                        .background(Capsule().fill(theme.surface.color.opacity(0.85)))
                        .padding(Space.s2)
                }
            }
        }
        .contentShape(Rectangle())
        // The double tap is checked first, so a single tap opens it a moment later.
        .onTapGesture(count: 2) { onDoubleTap?() }
        .onTapGesture(perform: onOpen)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onOpen() }
        .accessibilityLabel(message.isOwn ? "Your video" : "Video from \(MessagesUsername.display(message.sender))")
    }
}

/// How big a picture is in a chat: its own shape, no wider or taller than this, so the bubble's edge is the
/// picture's edge and it lines up with the messages around it.
func bubble(ratio: CGFloat) -> CGSize {
    let widest: CGFloat = 240, tallest: CGFloat = 320, narrowest: CGFloat = 120
    let width = min(widest, max(narrowest, tallest * ratio))
    return CGSize(width: width, height: min(tallest, max(narrowest, width / ratio)))
}

private extension View {
    func frame(_ size: CGSize) -> some View { frame(width: size.width, height: size.height) }
}

#if os(iOS)
extension VideoFiles {
    /// Where a video from the camera waits to be sent: Messages' own protected folder, which it empties.
    static func take(_ movie: URL) -> URL? {
        let copy = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension(movie.pathExtension)
        guard (try? FileManager.default.moveItem(at: movie, to: copy)) != nil else { return nil }
        protect(copy)
        return copy
    }
}
#endif

#if os(macOS)
import AppKit
import Foundation
import SwiftUI
import Testing
import TotalityUI
@testable import TotalityMessages

/// Writes the chat screen to a PNG for a person to look at, when TOTALITY_RENDER_DIR is set: the
/// composer and toolbar icons the owner chose (a raised capsule, filled grey glyphs on raised discs),
/// with Mail's toolbar in the same look. ImageRenderer draws ScrollView blank, so the chat is drawn
/// from what it holds.
@MainActor
@Suite struct RenderMessages {
    private func write(_ view: some View, name: String, to directory: String) throws {
        let renderer = ImageRenderer(content: view
            .frame(width: 393, height: 852, alignment: .top)
            .background(Theme.current.bg.color))
        renderer.scale = 2
        let image = try #require(renderer.nsImage)
        let tiff = try #require(image.tiffRepresentation)
        let png = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name))
    }

    nonisolated private static let now = Date(timeIntervalSince1970: 1_794_330_000)
    private static let them = "@mckay_clemens:usetotality.com"
    private static let me = "@mckay_test:usetotality.com"

    private var messages: [ChatMessage] {
        let minute: TimeInterval = 60
        return [
            ChatMessage(id: "1", sender: Self.them, body: "First end-to-end encrypted message on Totality.", isOwn: false, time: Self.now - 90 * minute),
            ChatMessage(id: "2", sender: Self.me, body: "Got it. Step 2 is on the simulator.", isOwn: true, time: Self.now - 88 * minute,
                        reactions: [ChatReaction(key: "❤️", count: 1, mine: false)]),
            ChatMessage(id: "3", sender: Self.them, body: "Are we still on for the Lisbon trip planning tonight?", isOwn: false, time: Self.now - 20 * minute),
            ChatMessage(id: "4", sender: Self.me, body: "Yes. I'll bring the list of places along the Tagus.", isOwn: true, time: Self.now - 18 * minute,
                        replyTo: ReplyPreview(sender: Self.them, text: "Are we still on for the Lisbon trip planning tonight?")),
            ChatMessage(id: "5", sender: Self.them, body: "Perfect. 7:30 at mine?", isOwn: false, time: Self.now - 2 * minute,
                        reactions: [ChatReaction(key: "👍", count: 1, mine: true)]),
        ]
    }

    @Test func render() async throws {
        guard let directory = ProcessInfo.processInfo.environment["TOTALITY_RENDER_DIR"] else { return }
        let model = ChatModel(channel: FakeChannel())
        for draft in ["", "See you at 7:30"] {
            let screen = VStack(spacing: 0) {
                ChatHeader()
                VStack(spacing: Space.s3) {
                    ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                        let previous = index > 0 ? messages[index - 1] : nil
                        Bubble(
                            message: message, model: model,
                            showsSender: !message.isOwn && previous?.sender != message.sender,
                            showsSeen: false,
                            onRetry: {}, onOpenPhoto: {}, onReply: {}, onDelete: {}
                        )
                    }
                }
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s3)
                Spacer(minLength: 0)
                MailToolbarSample()
                ComposerHost(draft: draft)
                    .padding(.bottom, Space.s4)
            }
            try write(screen, name: draft.isEmpty ? "chat-composer-empty.png" : "chat-composer-typing.png", to: directory)
        }

        // Open-once screens in both Light and Dark themes.
        let previousChoice = ThemeStore.shared.choice
        defer { ThemeStore.shared.choice = previousChoice }
        for (choice, suffix) in [(ThemeChoice.light, "light"), (ThemeChoice.dark, "dark")] {
            ThemeStore.shared.choice = choice

            let onceMessages: [ChatMessage] = [
                ChatMessage(id: "o1", sender: Self.me, body: "Photo", isOwn: true, time: Self.now - 20 * 60, kind: .photo(width: 100, height: 100), viewOnce: true),
                ChatMessage(id: "o2", sender: Self.me, body: "Photo", isOwn: true, time: Self.now - 15 * 60, kind: .photo(width: 100, height: 100), viewOnce: true, opened: true, openedBy: [Self.them: Self.now - 12 * 60], replayedBy: [Self.them: Self.now - 11 * 60]),
                ChatMessage(id: "o3", sender: Self.them, body: "Screenshot", isOwn: false, time: Self.now - 10 * 60, kind: .onceNotice(.screenshot), canReply: false),
                ChatMessage(id: "o4", sender: Self.them, body: "Photo", isOwn: false, time: Self.now - 6 * 60, kind: .photo(width: 100, height: 100), viewOnce: true),
                ChatMessage(id: "o5", sender: Self.them, body: "Video", isOwn: false, time: Self.now - 4 * 60, kind: .video(seconds: 8), viewOnce: true, opened: true, openedBy: ["@mckay_test:usetotality.com": Self.now - 3 * 60]),
                ChatMessage(id: "o6", sender: Self.them, body: "Saved", isOwn: false, time: Self.now - 2 * 60, kind: .onceNotice(.saved(media: .photo, targetSender: Self.me)), canReply: false),
            ]
            let onceScreen = VStack(spacing: 0) {
                ChatHeader()
                VStack(spacing: Space.s2 + 2) {
                    ForEach(onceMessages) { msg in
                        Bubble(
                            message: msg, model: ChatModel(channel: FakeChannel(), ownUserID: "@mckay_test:usetotality.com"),
                            showsSender: false, showsSeen: false,
                            onRetry: {}, onOpenPhoto: {}, onReply: {}, onDelete: {},
                            resolveName: { id in id == "@mckay_test:usetotality.com" ? "you" : "Rowan" }
                        )
                    }
                }
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s3)
                Spacer(minLength: 0)
                ComposerBar(canSend: false, onSend: {}, onCamera: {}) {
                    ComposerBar<EmptyView, EmptyView>.attachGlyph(busy: false)
                } field: {
                    Text("Message")
                        .font(Typeface.body)
                        .foregroundStyle(Theme.current.textTertiary.color)
                }
            }
            try write(onceScreen, name: "once-chat-\(suffix).png", to: directory)

            let chatsList = VStack(spacing: 0) {
                HStack {
                    Image(systemName: "chevron.left").font(Typeface.body.weight(.semibold))
                    Spacer()
                    Text("Messages").font(Typeface.headline)
                    Spacer()
                    Image(systemName: "square.and.pencil")
                }
                .foregroundStyle(Theme.current.textPrimary.color)
                .padding(.horizontal, Space.s4)
                .padding(.vertical, Space.s3)
                VStack(spacing: Space.s3) {
                    OnceChatsListSampleRow(name: "Rowan Vale", lastOnce: LastOncePreview(kind: .incomingNewPhoto, label: "New photo"), time: "2m", isChannel: false)
                    OnceChatsListSampleRow(name: "Jules Park", lastOnce: LastOncePreview(kind: .outgoingDelivered, label: "Delivered"), time: "14m", isChannel: false)
                    OnceChatsListSampleRow(name: "Mara Quinn", lastOnce: LastOncePreview(kind: .incomingOpenedPhoto, label: "Opened"), time: "1h", isChannel: false)
                    OnceChatsListSampleRow(name: "Ivy Chen", lastOnce: LastOncePreview(kind: .incomingNewVideo, label: "New video"), time: "Sat", isChannel: false)
                    OnceChatsListSampleRow(name: "Trail Updates", lastOnce: nil, time: "Sat", isChannel: true)
                }
                .padding(.horizontal, Space.s4)
                Spacer(minLength: 0)
            }
            try write(chatsList, name: "once-chats-list-\(suffix).png", to: directory)
        }
    }
}

private struct OnceChatsListSampleRow: View {
    let name: String
    let lastOnce: LastOncePreview?
    let time: String
    let isChannel: Bool

    var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s3) {
            Circle()
                .fill(theme.highlight.color)
                .frame(width: Space.s7, height: Space.s7)
                .overlay {
                    Image(systemName: isChannel ? "megaphone.fill" : "person.fill")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(lastOnce?.isNew == true ? Typeface.tileRow.weight(.medium) : Typeface.tileRow)
                    .foregroundStyle(theme.textPrimary.color)
                if let lastOnce {
                    HStack(spacing: 6) {
                        OnceMarkIcon(lastOnce: lastOnce.kind)
                            .foregroundStyle(lastOnce.isNew ? theme.accent.color : theme.textSecondary.color)
                        Text(lastOnce.label)
                            .font(lastOnce.isNew ? Typeface.caption.weight(.medium) : Typeface.caption)
                            .foregroundStyle(lastOnce.isNew ? theme.textPrimary.color : theme.textSecondary.color)
                    }
                } else {
                    Text("No messages yet")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(time)
                .font(Typeface.tileDetail)
                .foregroundStyle(theme.textSecondary.color)
            if !isChannel {
                Image(systemName: "camera")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(theme.textPrimary.color)
                    .frame(width: 34, height: 34)
                    .background(theme.highlight.color, in: Circle())
            }
        }
        .padding(Space.s3)
        .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
    }
}

/// The real composer layout. ImageRenderer can't draw the system menu or text field, so plain views
/// stand in for those two.
private struct ComposerHost: View {
    let draft: String

    var body: some View {
        let theme = Theme.current
        ComposerBar(canSend: !draft.isEmpty, onSend: {}) {
            ComposerBar<EmptyView, EmptyView>.attachGlyph(busy: false)
        } field: {
            Text(draft.isEmpty ? "Message" : draft)
                .font(Typeface.body)
                .foregroundStyle(draft.isEmpty ? theme.textTertiary.color : theme.textPrimary.color)
        }
    }
}

private struct ChatHeader: View {
    var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s2) {
            HStack {
                HStack(spacing: 2) {
                    Image(systemName: "chevron.left").font(Typeface.body.weight(.semibold))
                    Text("Messages").font(Typeface.body)
                }
                .foregroundStyle(theme.accent.color)
                Spacer()
                Text("mckay_clemens").font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                Spacer()
                ToolbarGlyph(systemImage: "ellipsis")
            }
            Label("Messages are end-to-end encrypted, photos too. The server can see who you talk to and when, but not what you send.", systemImage: "lock")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
                .multilineTextAlignment(.center)
                .padding(.top, Space.s2)
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s5)
    }
}

/// Mail's toolbar in the same look, drawn with the same icons Mail uses.
private struct MailToolbarSample: View {
    var body: some View {
        VStack(spacing: Space.s2) {
            Text("Mail's toolbar")
                .font(Typeface.micro)
                .foregroundStyle(Theme.current.textTertiary.color)
            HStack(spacing: Space.s3) {
                ToolbarIcon("Home", systemImage: "circle.hexagongrid.fill") {}
                ToolbarIcon("Mailboxes", systemImage: "tray.2.fill") {}
                Spacer()
                ToolbarIcon("New Message", systemImage: "square.and.pencil.circle.fill") {}
                ToolbarIcon("Select", systemImage: "checkmark.circle.fill") {}
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s4)
    }
}
#endif

import SwiftUI
import TotalityCore

/// The one share menu, always in this order: Send in a chat, Share to…, Copy link. Leave out what a thing
/// can't do, such as a link for something only you can open.
public struct ShareMenuItems: View {
    private let link: URL?
    private let onChat: (() -> Void)?
    @Environment(\.chatSharePresenter) private var presenter

    public init(link: URL? = nil, onChat: (() -> Void)? = nil) {
        self.link = link
        self.onChat = onChat
    }

    public var body: some View {
        if let onChat, presenter != nil {
            Button(ShareWords.chat, systemImage: "bubble.left", action: onChat)
        }
        if let link {
            ShareLink(item: link) { Label(ShareWords.system, systemImage: "square.and.arrow.up") }
            Button(ShareWords.copy, systemImage: "link") { Clipboard.copy(link) }
        }
    }
}

/// Sends or saves a file that's made only when it's asked for.
public struct ShareFileRow<Item: Transferable>: View {
    private let item: Item
    private let title: String
    private let name: String

    public init(_ title: String, item: Item, name: String) {
        self.title = title
        self.item = item
        self.name = name
    }

    public var body: some View {
        ShareLink(item: item, preview: SharePreview(name)) {
            Label(title, systemImage: "square.and.arrow.up")
        }
    }
}

/// A file made when it's shared, behind the one button that asks for it.
public struct ShareFilePill<Item: Transferable>: View {
    private let item: Item
    private let title: String
    private let name: String

    public init(_ title: String, item: Item, name: String) {
        self.title = title
        self.item = item
        self.name = name
    }

    public var body: some View {
        ShareLink(item: item, preview: SharePreview(name)) {
            Text(title)
                .font(Typeface.headline)
                .foregroundStyle(Theme.current.accentOn.color)
                .padding(Space.s3)
                .frame(maxWidth: .infinity)
                .background(Theme.current.accent.color, in: Capsule())
        }
        .buttonStyle(SoftPress())
    }
}

/// The share menu behind one pill or toolbar button.
public struct ShareMenu<Label: View>: View {
    private let items: ShareMenuItems
    private let label: Label

    public init(link: URL? = nil, onChat: (() -> Void)? = nil, @ViewBuilder label: () -> Label) {
        items = ShareMenuItems(link: link, onChat: onChat)
        self.label = label()
    }

    public var body: some View {
        Menu { items } label: { label }
            .menuStyle(.button)
            .buttonStyle(SoftPress())
            .accessibilityLabel("Share")
    }
}

public enum ShareWords {
    public static let chat = "Send in a chat"
    public static let social = "Post to Social"
    public static let system = "Share to…"
    public static let copy = "Copy link"
}

/// What saving or sharing a file means, said the same way wherever a file leaves Totality.
public struct ExportWarning: View {
    private let text: String

    /// `kind` as in "PDF" or "GPX file"; `extra` adds what's special about this file, such as a route.
    public init(_ kind: String, extra: String? = nil) {
        text = Self.words(kind) + (extra.map { " " + $0 } ?? "")
    }

    static func words(_ kind: String) -> String { "This makes an unencrypted \(kind) outside Totality." }

    public var body: some View {
        Label {
            Text(text).font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
        } icon: {
            Image(systemName: "exclamationmark.triangle").font(Typeface.caption).foregroundStyle(Theme.current.textPrimary.color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Where something added can come from, named and ordered the same way everywhere.
public enum AttachSource: CaseIterable {
    case camera, photos, files, reader, drive

    public var title: String {
        switch self {
        case .camera: "Camera"
        case .photos: "Photos"
        case .files: "Files"
        case .reader: "Reader"
        case .drive: "Google Drive"
        }
    }

    public var systemImage: String {
        switch self {
        case .camera: "camera"
        case .photos: "photo.on.rectangle"
        case .files: "folder"
        case .reader: "book"
        case .drive: "externaldrive"
        }
    }
}

extension Button where Label == SwiftUI.Label<Text, Image> {
    public init(_ source: AttachSource, action: @escaping () -> Void) {
        self.init(source.title, systemImage: source.systemImage, action: action)
    }
}

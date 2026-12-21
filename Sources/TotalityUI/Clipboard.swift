import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Use only from an explicit Copy or Paste action.
@MainActor public enum Clipboard {
    @discardableResult public static func copy(_ text: String) -> Bool {
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        return true
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(text, forType: .string)
        #else
        return false
        #endif
    }

    @discardableResult public static func copy(_ url: URL) -> Bool {
        #if canImport(UIKit)
        UIPasteboard.general.url = url
        return true
        #else
        return copy(url.absoluteString)
        #endif
    }

    public static func pasteText() -> String? {
        #if canImport(UIKit)
        return UIPasteboard.general.string
        #elseif canImport(AppKit)
        return NSPasteboard.general.string(forType: .string)
        #else
        return nil
        #endif
    }
}

/// Copying a recovery key has to be easy, because a password manager is the best place for it, but
/// it mustn't linger or travel to other devices.
public enum RecoveryKeyClipboard {
    @discardableResult
    @MainActor public static func copy(_ key: String, lifetime: Duration = .seconds(120)) -> Bool {
        #if canImport(UIKit)
        let expiry = Date().addingTimeInterval(Double(lifetime.components.seconds))
        UIPasteboard.general.setItems(
            [[UTType.plainText.identifier: key]],
            options: [.localOnly: true, .expirationDate: expiry]
        )
        return true
        #elseif canImport(AppKit)
        let board = NSPasteboard.general
        board.prepareForNewContents(with: .currentHostOnly)
        let change = board.changeCount
        let wrote = board.setString(key, forType: .string)
        // The marker asks clipboard managers to leave it alone. `.currentHostOnly` is what keeps it here.
        let concealed = wrote && board.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        guard wrote, concealed else {
            if board.changeCount == change { board.clearContents() }
            return false
        }
        let clear = { @MainActor in
            if board.changeCount == change { board.clearContents() }
        }
        var observer: NSObjectProtocol?
        observer = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { clear() }
        }
        Task { @MainActor in
            try? await Task.sleep(for: lifetime)
            clear()
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
        return true
        #else
        return false
        #endif
    }
}

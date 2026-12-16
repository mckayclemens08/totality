import SwiftUI

/// The caller owns storage. The editor returns Markdown only on an explicit save.
public protocol DocumentEditing: Sendable {
    @MainActor func editor(markdown: String, save: @escaping @MainActor (String) async -> Void) -> AnyView
}

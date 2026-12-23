import SwiftUI

extension Text {
    /// The words shown in an empty field. The system's own grey is too faint to read on glass.
    public static func prompt(_ words: String) -> Text {
        Text(words).foregroundStyle(Theme.current.textTertiary.color)
    }
}

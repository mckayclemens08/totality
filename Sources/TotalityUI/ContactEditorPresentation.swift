import SwiftUI
import TotalityCore

private struct ContactEditorKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable (ContactSeed) -> AnyView)? = nil
}

extension EnvironmentValues {
    public var contactEditor: (@MainActor @Sendable (ContactSeed) -> AnyView)? {
        get { self[ContactEditorKey.self] }
        set { self[ContactEditorKey.self] = newValue }
    }
}

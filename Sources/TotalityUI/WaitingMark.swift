import SwiftUI

/// On anything approved while offline, until it has gone.
public struct WaitingMark: View {
    public init() {}

    public var body: some View {
        Label("Sends when you’re online", systemImage: "clock")
            .font(Typeface.micro)
            .foregroundStyle(Theme.current.textSecondary.color)
    }
}

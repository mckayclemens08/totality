import SwiftUI
import TotalityUI

/// A group you've answered that isn't open yet. Nothing of it can be read until an admin's phone lets you in.
public struct GroupJoiningView: View {
    private let name: String
    private let onBack: () -> Void
    private let onCheck: () async -> Void

    public init(name: String?, onBack: @escaping () -> Void, onCheck: @escaping () async -> Void) {
        self.name = name ?? "Group"
        self.onBack = onBack
        self.onCheck = onCheck
    }

    public var body: some View {
        VStack(spacing: Space.s4) {
            ModuleHeader(name, backTitle: "Home", onBack: onBack) {
                HeaderMenu("More", systemImage: "ellipsis") {
                    Button("Check again", systemImage: "arrow.clockwise") { Task { await onCheck() } }
                }
            }
            EmptyCard("Joining", systemImage: "person.3", detail: "It opens once an admin’s phone lets you in.")
        }
    }
}

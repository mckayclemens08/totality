import SwiftUI
import TotalityUI

struct MailStateAction {
    let label: String
    let run: () -> Void
}

/// A full-page message, with the one thing that can be done about it.
struct MailStateView: View {
    let systemImage: String
    let title: String
    let detail: String
    var action: MailStateAction?
    /// The person's own address, shown so they can hand it out before mail starts.
    var address: String = ""

    var body: some View {
        // The glass canvas's empty board (2026-12-02).
        EmptyCard(title, systemImage: systemImage, detail: detail) {
            VStack(spacing: Space.s3) {
                if !address.isEmpty {
                    AddressLine("Your address", address: address)
                }
                if let action {
                    HeaderPill(action.label, isProminent: true, action: action.run)
                }
            }
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension View {
    /// For rows a swipe can cross. A Button also fires when a swipe ends on it.
    func tappable(_ action: @escaping () -> Void) -> some View {
        contentShape(Rectangle())
            .onTapGesture(perform: action)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }
}

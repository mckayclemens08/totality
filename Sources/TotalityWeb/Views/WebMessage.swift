import SwiftUI
import TotalityUI

/// A button on a message, with a quiet line under it when it needs explaining.
struct WebMessageAction {
    let label: String
    var note: String?
    let run: () -> Void
}

/// A full-page message, with the one thing that can be done about it.
struct WebMessage: View {
    let systemImage: String
    let title: String
    let detail: String
    var isProblem = false
    var action: WebMessageAction?
    var alternative: WebMessageAction?

    var body: some View {
        Group {
            if isProblem, action == nil && alternative == nil {
                ProblemCard(title, systemImage: systemImage, detail: detail)
            } else if isProblem {
                ProblemCard(title, systemImage: systemImage, detail: detail) { actions }
            } else if action != nil || alternative != nil {
                EmptyCard(title, systemImage: systemImage, detail: detail) { actions }
            } else {
                EmptyCard(title, systemImage: systemImage, detail: detail)
            }
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var actions: some View {
        if let action {
            HeaderPill(action.label, action: action.run)
        }
        if let alternative {
            VStack(spacing: Space.s2) {
                HeaderPill(alternative.label, action: alternative.run)
                if let note = alternative.note {
                    Text(note)
                        .font(Typeface.caption)
                        .foregroundStyle(Theme.current.textSecondary.color)
                        .multilineTextAlignment(.center)
                }
            }
        }
    }
}

import SwiftUI
import TotalityCore
import TotalityUI

/// Deleting an event, one question at a time: which of a repeating one, then whether guests hear of it.
struct CalendarDeleteSheet: View {
    let title: String
    let repeats: Bool
    /// Guests who were sent an invitation.
    let hasGuests: Bool
    /// What deleting does elsewhere, such as in Google Calendar.
    var detail: String? = nil
    let onDelete: (EditScope, Bool) -> Void
    let onClose: () -> Void
    @State private var scope = EditScope.thisOccurrence
    @State private var tellGuests = true

    static let scopes: [(EditScope, String)] = [
        (.thisOccurrence, "Only this one"), (.thisAndLater, "This and later"), (.allOccurrences, "All of them"),
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Metric.tileGap) {
                    if repeats {
                        GlassGroup {
                            ForEach(Self.scopes, id: \.1) { choice, name in
                                Button { scope = choice } label: {
                                    HStack {
                                        Text(name).font(Typeface.tileRow)
                                        Spacer()
                                        Image(systemName: scope == choice ? "checkmark.circle.fill" : "circle")
                                            .accessibilityHidden(true)
                                    }
                                    .frame(minHeight: Metric.headerButton)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(scope == choice ? .isSelected : [])
                            }
                        }
                        if hasGuests {
                            GlassGroup {
                                Toggle("Tell the guests", isOn: $tellGuests)
                                    .font(Typeface.tileRow)
                                    .frame(minHeight: Metric.headerButton)
                            }
                        }
                    }
                    if let detail {
                        Text(detail).font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
                    }
                    if !repeats, hasGuests {
                        HeaderPill("Delete and tell guests", expands: true, isDestructive: true) { onDelete(.allOccurrences, true) }
                        HeaderPill("Delete", expands: true, isDestructive: true) { onDelete(.allOccurrences, false) }
                    } else {
                        HeaderPill("Delete", expands: true, isDestructive: true) {
                            onDelete(repeats ? scope : .allOccurrences, hasGuests && tellGuests)
                        }
                    }
                }
                .padding(Space.s4)
                .foregroundStyle(Theme.current.textPrimary.color)
            }
            .background(Backdrop())
            .sheetHeader("Delete \(title)?", close: "Cancel", onClose: onClose)
        }
        .tint(Theme.current.accent.color)
        .presentationDetents([.medium, .large])
    }
}

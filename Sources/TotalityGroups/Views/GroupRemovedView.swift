import SwiftUI
import TotalityUI

/// In a group's place once someone takes this person out of it. Nothing of the group's is shown.
public struct GroupRemovedView: View {
    let model: GroupsModel
    let room: String
    let onClose: () -> Void

    public init(model: GroupsModel, room: String, onClose: @escaping () -> Void) {
        self.model = model
        self.room = room
        self.onClose = onClose
    }

    static func words(remover: String, name: String? = nil) -> String {
        (remover.isEmpty ? "You were removed." : "\(name ?? "@\(remover)") removed you.") + " Anything in your Reader is still yours."
    }

    @Environment(\.peopleFaces) private var faces

    public var body: some View {
        if let removal = model.removals.first(where: { $0.room == room }) {
            VStack(spacing: Space.s4) {
                ModuleHeader(removal.name, backTitle: "Home", onBack: onClose) { EmptyView() }
                VStack(spacing: Space.s4) {
                    Image(systemName: "rectangle.portrait.and.arrow.right").font(Typeface.title).fixedIcon()
                        .accessibilityHidden(true)
                    Text("You’re no longer in \(removal.name)").font(Typeface.screenTitle).multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                    Text(Self.words(remover: removal.remover, name: faces.map { $0.shownName(of: removal.remover) })).font(Typeface.callout)
                        .foregroundStyle(Theme.current.textSecondary.color).multilineTextAlignment(.center)
                    HeaderPill("Close", isProminent: true) { model.dismiss(removal); onClose() }
                }
                .frame(maxWidth: .infinity)
                .itemCard()
            }
            .foregroundStyle(Theme.current.textPrimary.color)
        }
    }
}

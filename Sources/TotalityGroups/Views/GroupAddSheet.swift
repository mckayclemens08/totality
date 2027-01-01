import SwiftUI
import TotalityCore
import TotalityUI

/// What the group's + can make or bring in.
public enum GroupAddChoice: String, Sendable, CaseIterable {
    case doc, list, database, channel, event, files, reader
}

extension GroupsModel {
    /// What this person can start here. Docs and files wait for a room of their own, so they're listed but off.
    func addChoices(in group: Group) -> [GroupAddChoice] {
        var choices: [GroupAddChoice] = []
        if canCreateDocs(in: group) { choices += [.doc, .list, .database] }
        if canAddChannels(in: group) { choices.append(.channel) }
        if !isSaved(group), canPost(to: .calendar, in: group), group.channels.contains(where: { $0.kind == .calendar }) {
            choices.append(.event)
        }
        if canCreateDocs(in: group) {
            choices.append(.files)
            if readerAttachments != nil { choices.append(.reader) }
        }
        return choices
    }
}

/// The group's Add sheet (approved mockup, gadd).
struct GroupAddSheet: View {
    @Bindable var model: GroupsModel
    let group: Group
    let choose: (GroupAddChoice) -> Void
    /// Things the + did before it opened this, kept in the sheet's menu.
    let other: (@escaping () -> Void) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var height: CGFloat = 0

    var body: some View {
        let choices = model.addChoices(in: group)
        let new = choices.filter { $0 != .files && $0 != .reader }
        let from = choices.filter { $0 == .files || $0 == .reader }
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s3) {
                ModuleHeader("Add", backTitle: "Close", onBack: { dismiss() }) { more }
                if !model.hasAvailablePoolRoom(in: group), model.canCreateDocs(in: group) {
                    Text(GroupsModel.poolEmptyMessage)
                        .font(Typeface.callout)
                        .foregroundStyle(Theme.current.textSecondary.color)
                        .itemCard()
                }
                if !new.isEmpty {
                    SectionLabel("New", sentenceCase: true)
                    card(new)
                }
                if !from.isEmpty {
                    SectionLabel("Add from", sentenceCase: true)
                    card(from)
                }
            }
            .padding(Space.s4)
            .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Backdrop())
        .presentationDetents(height > 0 ? [.height(height)] : [.large])
        .presentationDragIndicator(.visible)
    }

    private var more: some View {
        HeaderMenu("More", systemImage: "ellipsis") {
            Button("New group", systemImage: "person.3") { other { model.makingGroup = true } }
            Button("Join with a link", systemImage: "link") { other { model.joiningWithLink = true } }
            if let message = model.onNewMessage {
                Button("New message", systemImage: "bubble.left") { other(message) }
            }
            ForEach(model.groups.filter { model.hiddenRooms.contains($0.room) }) { hidden in
                Button("Show \(hidden.name)", systemImage: "eye") { model.setHidden(false, room: hidden.room) }
            }
        }
    }

    private func card(_ choices: [GroupAddChoice]) -> some View {
        VStack(spacing: 0) {
            ForEach(choices, id: \.self) { choice in
                let needsRoom = choice != .channel && choice != .event
                let look = Self.look(choice)
                Button { choose(choice) } label: {
                    GroupDocCardRow(look.title, subtitle: look.subtitle.isEmpty ? nil : look.subtitle,
                                    systemImage: look.systemImage, color: look.tone.color)
                }
                .buttonStyle(SoftPress())
                .disabled(needsRoom && !model.hasAvailablePoolRoom(in: group))
                if choice != choices.last { RowLine() }
            }
        }
        .docsCard()
    }

    static func look(_ choice: GroupAddChoice) -> GroupDocLook {
        switch choice {
        case .doc: GroupDocLook(title: "Doc", subtitle: "", systemImage: "doc.text", tone: .doc)
        case .list: GroupDocLook(title: "List", subtitle: "", systemImage: "checklist", tone: .list)
        case .database: GroupDocLook(title: "Database", subtitle: "", systemImage: "tablecells", tone: .database)
        case .channel: GroupDocLook(title: "Channel", subtitle: "", systemImage: "number", tone: .wiki)
        case .event: GroupDocLook(title: "Event", subtitle: "", systemImage: "calendar", tone: .pdf)
        case .files: GroupDocLook(title: "Files or a folder", subtitle: "", systemImage: "folder", tone: .doc)
        case .reader: GroupDocLook(title: "Reader", subtitle: "Drive included", systemImage: "book", tone: .photo)
        }
    }
}

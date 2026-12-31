import SwiftUI
import TotalityUI

/// What a group's channels alert this person about. Kept on this phone.
struct GroupNotificationsSheet: View {
    let model: GroupsModel
    let group: Group
    let onClose: () -> Void

    var body: some View {
        let theme = Theme.current
        let level = model.muteLevel(of: group)
        let channels = model.shownChannels(of: group).filter { $0.kind == .text && model.opens($0, in: group) }
        VStack(spacing: Space.s3) {
            ModuleHeader("Notifications", backTitle: "Close", onBack: onClose) { EmptyView() }
            PageScroll {
                VStack(spacing: Space.s3) {
                    VStack(spacing: Space.s3) {
                        ForEach(GroupMuteLevel.allCases, id: \.self) { choice in
                            Button { Task { await model.setMuteLevel(choice, for: group) } } label: {
                                HStack(spacing: Space.s3) {
                                    VStack(alignment: .leading, spacing: Space.s1) {
                                        Text(choice.rawValue).font(Typeface.headline)
                                        if choice == .mentions {
                                            Text("A direct @ still gets through")
                                                .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                                        }
                                    }
                                    Spacer(minLength: Space.s2)
                                    Image(systemName: level == choice ? "checkmark.circle.fill" : "circle")
                                        .font(Typeface.title).fixedIcon().accessibilityHidden(true)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(SoftPress())
                            .accessibilityAddTraits(level == choice ? .isSelected : [])
                            if choice != .nothing { Divider() }
                        }
                    }
                    .itemCard()
                    if !channels.isEmpty {
                        VStack(spacing: Space.s3) {
                            ForEach(channels) { channel in
                                SwitchRow(channel.name, isOn: Binding(
                                    get: { level != .nothing && !model.channelMuted(channel) },
                                    set: { on in Task { await model.muteChannel(channel, in: group, muted: !on) } }))
                                    .disabled(level == .nothing)
                                if channel.id != channels.last?.id { Divider() }
                            }
                        }
                        .itemCard()
                    }
                }
                .disabled(model.updatingMutes)
            }
        }
        .headerPageInsets()
        .foregroundStyle(theme.textPrimary.color)
        .background(Backdrop().ignoresSafeArea())
        .halfSheet()
    }
}

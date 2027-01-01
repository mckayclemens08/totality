import SwiftUI
import TotalityCore
import TotalityUI

/// Every Social setting on one page, opened by the gear on your profile (approved redesign, 2026-12-05):
/// Profile, Privacy, People and Interactions, in the same grouped glass as the Account page.
/// Each change saves as it's made, and goes back if the server turns it down.
struct SocialSettingsView: View {
    let model: SocialModel
    let onEditCover: (() -> Void)?
    let onClose: () -> Void
    @State private var saving = false
    @State private var editingCloseFriends = false
    @State private var showingRequests = false
    @State private var showingBlocked = false
    @State private var showingBlockedGroups = false
    @State private var blockedCount: Int?
    @AppStorage(LikeCountsPreference.key) private var hideEverywhere = false
    @AppStorage(VideoPreload.mobileDataKey) private var preloadOnMobileData = true

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s2) {
                    GlassGroup {
                        toggle("Private account", detail: "You approve each follower", isOn: setting(\.privateAccount))
                        if model.settings.privateAccount {
                            row("Follow requests", value: "\(model.followRequests.count)") { showingRequests = true }
                        }
                    }

                    label("Who can comment")
                    GlassGroup {
                        ForEach(Reach.allCases) { reach in
                            choice(reach, selected: model.settings.whoCanComment == reach) { setting(\.whoCanComment).wrappedValue = reach }
                        }
                    }
                    if let excluded = model.settings.whoCanComment.cannotComment { note(excluded) }

                    GlassGroup {
                        reachMenu("Who can message you", choices: Reach.forMessages, selection: setting(\.whoCanMessage))
                        row("Close friends", value: "\(model.closeFriends.count)") { editingCloseFriends = true }
                            .disabled(model.privateReason != nil)
                        if model.blockList != nil { row("Blocked", value: blockedCount.map { "\($0)" }) { showingBlocked = true } }
                        if PublicGroupsRouter.shared.directory != nil { row("Blocked groups", value: nil) { showingBlockedGroups = true } }
                        toggle("Hide like counts", detail: "Others won't see the likes on your posts.", isOn: setting(\.hideLikeCounts))
                        toggle("Hide likes everywhere", detail: "On this phone", isOn: $hideEverywhere)
                    }
                    .padding(.top, Space.s3)
                    if let excluded = model.settings.whoCanMessage.cannotMessage { note(excluded) }

                    GlassGroup {
                        Toggle(isOn: $preloadOnMobileData) {
                            Text("Preload videos on mobile data").font(Typeface.tileRow).foregroundStyle(Theme.current.textPrimary.color)
                        }
                        .tint(Theme.current.accent.color)
                        .frame(minHeight: Metric.headerButton)
                    }
                    .padding(.top, Space.s3)

                    GlassGroup { BlueskySettingsSection(model: model).padding(.vertical, Space.s2) }
                        .padding(.top, Space.s3)
                }
                .padding(.horizontal, Space.s4)
                .padding(.bottom, Space.s5)
                .disabled(saving)
            }
            .topScrollFade()
            .safeAreaInset(edge: .top, spacing: 0) {
                ModuleHeader("Privacy", backTitle: "Close", onBack: onClose) {
                    if saving { ProgressView().tint(Theme.current.textSecondary.color) }
                    if model.onEditProfile != nil || onEditCover != nil {
                        HeaderMenu("More", systemImage: "ellipsis") {
                            if let edit = model.onEditProfile {
                                Button("Edit profile", systemImage: "person.crop.circle") { onClose(); edit() }
                            }
                            if let onEditCover { Button("Cover photo", systemImage: "photo", action: onEditCover) }
                        }
                    }
                }
                .padding(.horizontal, Space.s4)
                .padding(.vertical, Space.s2)
            }
            .background(Backdrop().ignoresSafeArea())
            .hidesNavigationBar()
            .noticeBanner(Binding(get: { model.notice }, set: { model.notice = $0 }))
        }
        // Counted again when the list closes, so an unblock shows.
        .task(id: showingBlocked) {
            if !showingBlocked, let names = try? await model.blockList?.names() { blockedCount = names.count }
        }
        .sheet(isPresented: $editingCloseFriends) { CloseFriendsView(model: model) { editingCloseFriends = false } }
        .sheet(isPresented: $showingBlocked) {
            if let list = model.blockList { BlockedPeopleSheet(list) { showingBlocked = false } }
        }
        .sheet(isPresented: $showingBlockedGroups) {
            if let directory = PublicGroupsRouter.shared.directory { BlockedGroupsSheet(directory: directory) { showingBlockedGroups = false } }
        }
        .sheet(isPresented: $showingRequests) { FollowRequestsView(model: model) { showingRequests = false } }
    }

    /// A binding to one setting that saves the whole set the moment it changes.
    private func setting<Value>(_ path: WritableKeyPath<SocialSettings, Value>) -> Binding<Value> {
        Binding(
            get: { model.settings[keyPath: path] },
            set: { value in
                var next = model.settings
                next[keyPath: path] = value
                Task {
                    saving = true
                    _ = await model.save(next)
                    saving = false
                }
            }
        )
    }

    private func choice(_ reach: Reach, selected: Bool, action: @escaping () -> Void) -> some View {
        let theme = Theme.current
        return Button(action: action) {
            HStack {
                Text(reach.name).font(Typeface.tileRow).foregroundStyle(theme.textPrimary.color)
                Spacer(minLength: Space.s2)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(Typeface.headline)
                    .foregroundStyle(selected ? theme.accent.color : theme.textTertiary.color)
            }
            .frame(minHeight: Metric.headerButton)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func note(_ text: String) -> some View {
        Text(text).font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
            .padding(.horizontal, Space.s2)
    }

    private func label(_ text: String) -> some View {
        SectionLabel(text).padding(.top, Space.s4)
    }

    private func row(_ title: String, value: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) { SettingsRow(title, value: value) }.buttonStyle(SoftPress())
    }

    private func toggle(_ title: String, detail: String, isOn: Binding<Bool>) -> some View {
        let theme = Theme.current
        return Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: Space.s1 / 2) {
                Text(title).font(Typeface.tileRow).foregroundStyle(theme.textPrimary.color)
                Text(detail).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
            .padding(.vertical, Space.s2)
        }
        .tint(theme.accent.color)
        .frame(minHeight: Metric.headerButton)
    }

    private func reachMenu(_ title: String, choices: [Reach], selection: Binding<Reach>) -> some View {
        let theme = Theme.current
        return Menu {
            Picker(title, selection: selection) {
                ForEach(choices) { Text($0.name).tag($0) }
            }
        } label: {
            HStack(spacing: Space.s2) {
                Text(title).font(Typeface.tileRow).foregroundStyle(theme.textPrimary.color)
                Spacer(minLength: Space.s2)
                Text(selection.wrappedValue.name).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                Image(systemName: "chevron.up.chevron.down").font(Typeface.caption).foregroundStyle(theme.textTertiary.color)
            }
            .frame(minHeight: Metric.headerButton)
            .contentShape(Rectangle())
        }
        .accessibilityValue(selection.wrappedValue.name)
    }
}

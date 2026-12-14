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
    @AppStorage(LikeCountsPreference.key) private var hideEverywhere = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s2) {
                    if model.onEditProfile != nil || onEditCover != nil {
                        label("Profile")
                        GlassGroup {
                            if let edit = model.onEditProfile {
                                row("Edit profile", detail: "Photo, name, bio and links") { onClose(); edit() }
                            }
                            if let onEditCover {
                                if model.onEditProfile != nil { divider }
                                row("Cover photo", detail: "The picture across the top of your profile") { onEditCover() }
                            }
                        }
                    }

                    label("Privacy")
                    GlassGroup {
                        toggle("Private account", detail: "Only followers you approve see your public posts.",
                               isOn: setting(\.privateAccount))
                        if model.settings.privateAccount {
                            divider
                            row("Follow requests", value: "\(model.followRequests.count)") { showingRequests = true }
                        }
                    }

                    label("People")
                    GlassGroup {
                        row("Close friends", value: "\(model.closeFriends.count)") { editingCloseFriends = true }
                            .disabled(model.privateReason != nil)
                    }

                    label("For you")
                    GlassGroup { BlueskySettingsSection(model: model).padding(.vertical, Space.s3) }

                    label("Interactions")
                    GlassGroup {
                        reachMenu("Who can comment", choices: Reach.allCases, selection: setting(\.whoCanComment))
                        divider
                        reachMenu("Who can message you", choices: Reach.forMessages, selection: setting(\.whoCanMessage))
                        divider
                        toggle("Hide likes on my posts", detail: "Others won't see your like counts. You still will.",
                               isOn: setting(\.hideLikeCounts))
                        divider
                        toggle("Hide likes everywhere", detail: "On this phone, no post shows its like count.", isOn: $hideEverywhere)
                    }
                }
                .padding(.horizontal, Space.s4)
                .padding(.bottom, Space.s5)
                .disabled(saving)
            }
            .topScrollFade()
            .safeAreaInset(edge: .top, spacing: 0) {
                ZStack {
                    Text("Settings").font(Typeface.headline).foregroundStyle(Theme.current.textPrimary.color)
                    HStack {
                        HeaderButton("Close", systemImage: "xmark", action: onClose)
                        Spacer()
                        if saving { ProgressView().tint(Theme.current.textSecondary.color) }
                    }
                }
                .padding(.horizontal, Space.s4)
                .padding(.vertical, Space.s2)
            }
            .background(Backdrop().ignoresSafeArea())
            .hidesNavigationBar()
            .noticeBanner(Binding(get: { model.notice }, set: { model.notice = $0 }))
        }
        .sheet(isPresented: $editingCloseFriends) { CloseFriendsView(model: model) { editingCloseFriends = false } }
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

    private var divider: some View {
        Rectangle().fill(Theme.current.textSecondary.color.opacity(Glass.chip)).frame(height: Space.hairline)
    }

    private func label(_ text: String) -> some View {
        Text(text.uppercased())
            .font(Typeface.tileLabel)
            .tracking(Typeface.tileLabelTracking)
            .foregroundStyle(Theme.current.textSecondary.color)
            .padding(.leading, Space.s2)
            .padding(.top, Space.s4)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ title: String, detail: String? = nil, value: String? = nil, action: @escaping () -> Void) -> some View {
        let theme = Theme.current
        return Button(action: action) {
            HStack(spacing: Space.s2) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Typeface.tileRow).foregroundStyle(theme.textPrimary.color)
                    if let detail { Text(detail).font(Typeface.caption).foregroundStyle(theme.textSecondary.color) }
                }
                Spacer(minLength: Space.s2)
                if let value { Text(value).font(Typeface.caption).foregroundStyle(theme.textSecondary.color) }
                Image(systemName: "chevron.right").font(Typeface.caption).foregroundStyle(theme.textTertiary.color)
            }
            .frame(minHeight: Metric.headerButton + Space.s1)
            .padding(.vertical, Space.s1)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
    }

    private func toggle(_ title: String, detail: String, isOn: Binding<Bool>) -> some View {
        let theme = Theme.current
        return Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Typeface.tileRow).foregroundStyle(theme.textPrimary.color)
                Text(detail).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
        }
        .tint(theme.accent.color)
        .frame(minHeight: Metric.headerButton + Space.s1)
        .padding(.vertical, Space.s1)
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
            .frame(minHeight: Metric.headerButton + Space.s1)
            .padding(.vertical, Space.s1)
            .contentShape(Rectangle())
        }
        .accessibilityValue(selection.wrappedValue.name)
    }
}

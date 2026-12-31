import SwiftUI
import TotalityUI

/// Privacy: blocking, safe search, what sites may use, and clearing what this device keeps.
struct WebSettingsView: View {
    let model: WebModel
    let onClose: () -> Void

    @AppStorage(SafeSearch.key) private var safety = SafeSearch.moderate.rawValue
    @State private var reach = WebClearing.lastHour
    @State private var clearing = false
    @State private var cleared: WebClearing?
    @State private var showingPermissions = false
    @State private var clearingSites = false
    @State private var clearedSites = false

    var body: some View {
        let theme = Theme.current
        WebSheet(title: "Privacy", onClose: onClose) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    card {
                        Toggle(isOn: Binding(get: { model.isBlockingOn }, set: { model.setBlocking($0) })) {
                            VStack(alignment: .leading, spacing: 0) {
                                Text("Block ads and trackers")
                                    .font(Typeface.body)
                                    .foregroundStyle(theme.textPrimary.color)
                                detail(model.blockingListDate.map { "List from \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "Trackers aren't being blocked.")
                            }
                        }
                        .tint(theme.accent.color)
                        ForEach(model.unblockedSites, id: \.self) { site in
                            HStack(spacing: Space.s2) {
                                detail("Off on \(site)")
                                Spacer(minLength: 0)
                                HeaderPill("Turn on") { model.setBlocking(true, for: site) }
                            }
                        }
                        Text("Safe search")
                            .font(Typeface.body)
                            .foregroundStyle(theme.textPrimary.color)
                        FilterPills(SafeSearch.allCases, selection: Binding(
                            get: { SafeSearch(rawValue: safety) ?? .moderate },
                            set: { safety = $0.rawValue }
                        )) { $0.label }
                        .accessibilityLabel("Safe search")
                        permissions
                    }
                    card {
                        ForEach(WebClearing.allCases) { choice in
                            Button {
                                reach = choice
                                cleared = nil
                            } label: {
                                HStack {
                                    Text(choice.label)
                                        .font(Typeface.body)
                                        .foregroundStyle(theme.textPrimary.color)
                                    Spacer(minLength: 0)
                                    Image(systemName: reach == choice ? "checkmark.circle.fill" : "circle")
                                        .font(Typeface.title)
                                        .foregroundStyle(reach == choice ? theme.accent.color : theme.textSecondary.color)
                                        .accessibilityHidden(true)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(reach == choice ? .isSelected : [])
                        }
                    }
                    HeaderPill(cleared == reach ? "Cleared" : "Clear history and site data", expands: true, isDestructive: cleared != reach) {
                        clearing = true
                    }
                    HeaderPill(clearedSites ? "Cleared" : "Sign out of all sites", expands: true, isDestructive: !clearedSites) { clearingSites = true }
                        .disabled(clearedSites)
                    detail("Sites keep you signed in in normal tabs. This data stays on this device and is protected by the device's own encryption, not by your Totality key.")
                    detail(WebCopy.blockingCredit)
                    Link("easylist.to", destination: URL(string: "https://easylist.to")!)
                        .font(Typeface.callout)
                        .underline()
                        .foregroundStyle(theme.accent.color)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Space.s4)
            }
        }
        .confirmationDialog(
            reach == .everything ? "Clear all history and site data?" : "Clear history and site data: \(reach.label.lowercased())?",
            isPresented: $clearing, titleVisibility: .visible
        ) {
            Button("Clear", role: .destructive) {
                let reach = reach
                Task { if await model.clearBrowsing(reach) { cleared = reach } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("History, cookies and sign-ins, saved copies of pages and tab pictures \(reach.span) leave this device. Bookmarks, downloads and site permissions stay. This can’t be undone.")
        }
        .confirmationDialog("Sign out of all sites?", isPresented: $clearingSites, titleVisibility: .visible) {
            Button("Sign out of all sites", role: .destructive) {
                Task { clearedSites = await model.clearSiteData() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes cookies and site data for your normal tabs on this device.")
        }
    }

    @ViewBuilder private var permissions: some View {
        let theme = Theme.current
        Button {
            showingPermissions.toggle()
        } label: {
            HStack {
                Text("Site permissions")
                    .font(Typeface.body)
                    .foregroundStyle(theme.textPrimary.color)
                Spacer(minLength: 0)
                detail("\(model.sitePermissions.count)")
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue("\(model.sitePermissions.count)")
        if showingPermissions {
            detail(WebCopy.permissions)
            ForEach(model.sitePermissions) { permission in
                HStack(spacing: Space.s2) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(permission.site.replacing(/^https:\/\//, with: ""))
                            .font(Typeface.body)
                            .foregroundStyle(theme.textPrimary.color)
                        detail("\(permission.kind.rawValue.capitalized) \(permission.isAllowed ? "allowed" : "not allowed")")
                    }
                    Spacer(minLength: 0)
                    HeaderPill("Forget") { model.forget(permission) }
                }
            }
        }
    }

    private func detail(_ text: String) -> some View {
        Text(text)
            .font(Typeface.caption)
            .foregroundStyle(Theme.current.textSecondary.color)
    }

    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Space.s3, content: content)
            .padding(Space.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.lg))
    }
}

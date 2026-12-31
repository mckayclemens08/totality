import SwiftUI
import TotalityUI

struct WebSettingsView: View {
    let model: WebModel
    let onClose: () -> Void

    @AppStorage(SafeSearch.key) private var safety = SafeSearch.moderate.rawValue
    @State private var clearingSites = false
    @State private var clearedSites = false

    var body: some View {
        let theme = Theme.current
        WebSheet(title: "Web settings", onClose: onClose) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s5) {
                    VStack(alignment: .leading, spacing: Space.s2) {
                        SectionLabel("Safe search")
                        FilterPills(SafeSearch.allCases, selection: Binding(
                            get: { SafeSearch(rawValue: safety) ?? .moderate },
                            set: { safety = $0.rawValue }
                        )) { $0.label }
                        .accessibilityLabel("Safe search")
                    }
                    VStack(alignment: .leading, spacing: Space.s2) {
                        SectionLabel("Ad and tracker blocking")
                        Text(WebCopy.blockingCredit)
                            .font(Typeface.body)
                            .foregroundStyle(theme.textSecondary.color)
                        Text(model.blockingListDate.map { "List from \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "Trackers aren't being blocked.")
                            .font(Typeface.body)
                            .foregroundStyle(theme.textPrimary.color)
                        Link("easylist.to", destination: URL(string: "https://easylist.to")!)
                            .font(Typeface.callout)
                            .underline()
                            .foregroundStyle(theme.accent.color)
                        ForEach(model.unblockedSites, id: \.self) { site in
                            HStack(spacing: Space.s2) {
                                Text("Off on \(site)")
                                    .font(Typeface.body)
                                    .foregroundStyle(theme.textPrimary.color)
                                Spacer(minLength: 0)
                                HeaderPill("Turn on") { model.setBlocking(true, for: site) }
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: Space.s2) {
                        SectionLabel("Camera, microphone, and location")
                        Text(WebCopy.permissions)
                            .font(Typeface.body)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    VStack(alignment: .leading, spacing: Space.s2) {
                        SectionLabel("Sign-ins and site data")
                        Text("Sites keep you signed in in normal tabs. This data stays on this device and is protected by the device's own encryption, not by your Totality key.")
                            .font(Typeface.body)
                            .foregroundStyle(theme.textSecondary.color)
                        HeaderPill(clearedSites ? "Cleared" : "Sign out of all sites", isDestructive: !clearedSites) { clearingSites = true }
                            .disabled(clearedSites)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Space.s4)
            }
        }
        .confirmationDialog("Sign out of all sites?", isPresented: $clearingSites, titleVisibility: .visible) {
            Button("Sign out of all sites", role: .destructive) {
                Task {
                    clearedSites = await model.clearSiteData()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes cookies and site data for your normal tabs on this device.")
        }
    }
}

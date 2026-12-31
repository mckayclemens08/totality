import SwiftUI
import TotalityCore
import TotalityUI

/// What the Calendar says about Google, in one place so it stays literally true (CLAUDE.md rule 5).
enum GoogleCalendarWording {
    /// The one line before connecting.
    static let intro = "Google can read what's in a Google calendar."

    /// The rest, on the page Connect opens.
    static let connecting = "Google can read your Google calendars, so they aren't end-to-end encrypted. This device keeps a copy encrypted with your key, and nothing from them goes to Totality's server. Once you allow editing, you can change your own Google calendars, and nothing reaches Google until you press Save to Google."

    static let empty = "No Google account is connected yet."

    static func allowing(_ account: String) -> String {
        "\(account) is connected for other parts of Totality. Allow its calendars with one tap on Google's page."
    }

    static func synced(_ date: Date?) -> String {
        guard let date else { return "Not read from Google yet. Pull down on the Calendar to read it." }
        return "Updated \(date.ago())."
    }

    static func disconnecting(alsoEnds: Set<GoogleUse>) -> String {
        let base = "Totality's access is taken back at Google, and this account's calendars leave this device. Nothing at Google is deleted."
        let others = GoogleUse.allCases.filter(alsoEnds.contains).map(\.name)
        guard !others.isEmpty else { return base }
        return base + " Google takes back all of Totality's access at once, so \(ListFormatter.localizedString(byJoining: others)) for this account stop too, until you connect it again."
    }

    static func origin(_ calendar: String, canEdit: Bool = false) -> String {
        canEdit
            ? "From your \(calendar) Google calendar. Google can read it, and this device keeps an encrypted copy."
            : "From your \(calendar) Google calendar. It's read-only here. Google can read it, and this device keeps an encrypted copy."
    }

    /// Said wherever a change goes to Google (CLAUDE.md rule 5).
    static let savedToGoogle = "Saved to Google Calendar. Google can read this event."
    static let allowEditing = "This is your own Google calendar. Allow editing to change its events here."
    static let repeatStaysGoogle = "To change how this event repeats, use Google Calendar."
    static let guestsUntouched = "Google won't email the guests about this change, and they stay as they are."
    static let deleteDetail = "It goes to Google Calendar's bin, which keeps it for 30 days."

    /// Why a change didn't reach Google. Offline says the draft waits for the person (issue 88, decision 7).
    static func notSaved(_ problem: GoogleCalendarProblem) -> String {
        switch problem {
        case .offline: "You're offline. This saves to Google when you're back online and press Save again."
        case .notAllowed: "Google didn't allow this change. Totality only changes events on your own calendars, once you allow editing."
        default: problem.message
        }
    }
}

/// The Google part of the Calendars sheet: each connected account with a switch per calendar, a way
/// to allow Calendar on an account already connected for something else, and Connect.
struct GoogleCalendarsSection: View {
    let model: CalendarModel
    let signingIn: GoogleWebSignIn
    let disconnect: (String) -> Void
    @State private var consent: Consent?

    private struct Consent: Identifiable {
        let account: String?
        var id: String { account ?? "" }
    }

    private func connectPage(_ account: String?) -> some View {
        VStack(spacing: Space.s3) {
            ModuleHeader("Google Calendar", backTitle: "Close", onBack: { consent = nil })
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s2)
            ScrollView {
                GlassGroup {
                    VStack(alignment: .leading, spacing: Space.s3) {
                        Text(GoogleCalendarWording.connecting)
                            .font(Typeface.body)
                            .foregroundStyle(Theme.current.textSecondary.color)
                        HStack(spacing: Space.s2) {
                            HeaderPill("Continue with Google") {
                                Task {
                                    if let account {
                                        await model.connectGoogle(account, signingIn: signingIn)
                                    } else {
                                        await model.connectGoogle(signingIn: signingIn)
                                    }
                                    consent = nil
                                }
                            }
                            .disabled(model.isConnectingGoogle)
                            if model.isConnectingGoogle { ProgressView().controlSize(.small) }
                        }
                    }
                    .padding(.vertical, Space.s2)
                }
                .padding(Space.s4)
            }
            .topScrollFade()
        }
        .foregroundStyle(Theme.current.textPrimary.color)
        .background(Backdrop())
    }

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s2) {
            SectionLabel("Google")
            GlassGroup {
                VStack(alignment: .leading, spacing: Space.s3) {
                    if model.googleAccounts.isEmpty {
                        Text(GoogleCalendarWording.intro)
                            .font(Typeface.callout)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    ForEach(model.googleNeedsAllowing, id: \.self) { account in
                        VStack(alignment: .leading, spacing: Space.s2) {
                            Text(GoogleCalendarWording.allowing(account))
                                .font(Typeface.callout)
                                .foregroundStyle(theme.textSecondary.color)
                            HeaderPill("Allow Calendar for \(account)") { consent = Consent(account: account) }
                                .disabled(model.isConnectingGoogle)
                        }
                    }
                    HStack(spacing: Space.s2) {
                        HeaderPill("Connect Google Calendar", systemImage: "plus") { consent = Consent(account: nil) }
                            .disabled(model.isConnectingGoogle)
                        if model.isConnectingGoogle { ProgressView().controlSize(.small) }
                    }
                }
                .padding(.vertical, Space.s2)
            }
        }
        .sheet(item: $consent) { asked in
            connectPage(asked.account)
                .presentationDetents([.medium, .large])
        }
        ForEach(model.googleAccounts) { account in
            VStack(alignment: .leading, spacing: Space.s2) {
                Text(account.address)
                    .font(Typeface.tileLabel)
                    .foregroundStyle(Theme.current.textSecondary.color)
                    .accessibilityAddTraits(.isHeader)
                GlassGroup {
                    VStack(alignment: .leading, spacing: Space.s3) {
                        if model.isSyncingGoogle && account.calendars.isEmpty {
                            HStack(spacing: Space.s2) {
                                ProgressView().controlSize(.small)
                                Text("Reading this account's calendars")
                            }
                            .font(Typeface.callout)
                            .foregroundStyle(theme.textSecondary.color)
                        }
                        ForEach(account.calendars) { calendar in
                            Toggle(isOn: visible(calendar, in: account)) {
                                VStack(alignment: .leading, spacing: Space.s1) {
                                    Text(calendar.info.title).font(Typeface.body)
                                    if calendar.info.isSubscribed {
                                        Text("Subscribed")
                                            .font(Typeface.caption)
                                            .foregroundStyle(theme.textSecondary.color)
                                    }
                                }
                            }
                        }
                        if let problem = model.googleProblems[account.address] {
                            Text(problem.message)
                                .font(Typeface.caption)
                                .foregroundStyle(theme.danger.color)
                            if problem == .expired || problem == .notAllowed {
                                HeaderPill("Connect again") {
                                    Task { await model.connectGoogle(account.address, signingIn: signingIn) }
                                }
                                .disabled(model.isConnectingGoogle)
                            }
                        }
                        HeaderPill("Disconnect", isDestructive: true) { disconnect(account.address) }
                    }
                    .padding(.vertical, Space.s2)
                }
                Text(GoogleCalendarWording.synced(account.syncedAt))
                    .font(Typeface.caption)
                    .foregroundStyle(Theme.current.textSecondary.color)
            }
        }
    }

    private func visible(_ calendar: GoogleCalendarState, in account: GoogleCalendarAccount) -> Binding<Bool> {
        Binding(
            get: { calendar.isOn },
            set: { on in Task { await model.setVisible(on, googleCalendar: calendar, account: account.address) } }
        )
    }
}

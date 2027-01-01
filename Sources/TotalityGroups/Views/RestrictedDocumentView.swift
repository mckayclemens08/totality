import SwiftUI
import TotalityCore
import TotalityUI

/// A time today, a weekday this week, a date before that.
enum GroupDocDay {
    static func text(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day, days < 7 {
            return date.formatted(.dateTime.weekday(.wide))
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

/// A private link to a group doc (mockup screen 11). It shows no title or contents until access is granted.
/// When the doc already opens for this account, it hands over to the Docs tab.
struct RestrictedDocumentView: View {
    let model: GroupsModel
    let link: GroupDocLink
    let onOpen: (GroupDoc) -> Void
    let onDone: () -> Void

    @State private var state: GroupDocLinkState = .checking
    @State private var confirming = false
    @State private var sending = false
    @State private var requestFailed = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    content
                }
                .padding(Space.s4)
            }
            .background(Backdrop().ignoresSafeArea())
            .sheetHeader("Shared document", close: "Done", onClose: onDone)
            .task(id: link) { await check() }
            .onChange(of: model.privateMessageRevision) {
                if state == .pending { Task { await check() } }
            }
            .sheet(isPresented: $confirming) { requestSheet }
        }
    }

    @ViewBuilder
    private var content: some View {
        let theme = Theme.current
        Text("Private link")
            .font(Typeface.caption)
            .foregroundStyle(theme.textSecondary.color)
        if requestFailed {
            ProblemCard("Your request didn’t reach the owner.", systemImage: "exclamationmark.triangle", detail: model.notice ?? "Check your connection.") {
                HeaderPill("Try the request again", isProminent: true) { Task { await send() } }
                    .disabled(sending)
            }
        } else {
            switch state {
            case .checking, .canOpen:
                HStack(spacing: Space.s2) {
                    Spacer(minLength: 0)
                    ProgressView("Checking access…")
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textSecondary.color)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, Space.s6)
            case .noAccess:
                EmptyCard("You don’t have access", systemImage: "lock") {
                    HeaderPill("Request access", isProminent: true) { confirming = true }
                }
            case .pending:
                EmptyCard("Request sent", systemImage: "checkmark")
            case .declined(let decline):
                EmptyCard("Declined", systemImage: "hand.raised", detail: "@\(decline.by), \(GroupDocDay.text(decline.date))")
            case .failed(let message):
                ProblemCard("Couldn’t check access", systemImage: "exclamationmark.triangle", detail: message) {
                    HeaderPill("Try again", isProminent: true) { Task { await check() } }
                }
            }
        }
    }

    private var requestSheet: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s4) {
            Text("Request view access?")
                .font(Typeface.title)
                .foregroundStyle(theme.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            Text("The owner will see your name and the permission you’re requesting.")
                .font(Typeface.callout)
                .foregroundStyle(theme.textSecondary.color)
            HeaderPill("Send request", isProminent: true, expands: true) {
                confirming = false
                Task { await send() }
            }
            .disabled(sending)
            HeaderPill("Cancel", expands: true) { confirming = false }
        }
        .padding(Space.s4)
        .fitsItsSheet()
        .halfSheet()
        .background(Backdrop().ignoresSafeArea())
    }

    private func check() async {
        requestFailed = false
        state = .checking
        let next = await model.docLinkState(link)
        state = next
        if case .canOpen(let doc) = next { onOpen(doc) }
    }

    private func send() async {
        guard !sending else { return }
        sending = true
        defer { sending = false }
        model.notice = nil
        if await model.requestDocAccess(link) {
            requestFailed = false
            state = .pending
        } else {
            requestFailed = true
        }
    }
}

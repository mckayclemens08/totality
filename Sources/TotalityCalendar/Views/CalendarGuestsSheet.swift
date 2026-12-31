import SwiftUI
import TotalityUI

/// Who's invited to one of the person's events. Only Send invites sends anything.
struct CalendarGuestsSheet: View {
    let model: CalendarModel
    let eventID: UUID
    let onClose: () -> Void
    @State private var guests: [EventGuest] = []
    @State private var typed = ""
    @State private var sending = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: Metric.tileGap) {
                    TextField("Email", text: $typed, prompt: .prompt("Email"))
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.emailAddress)
                        #endif
                        .raisedField()
                        .onSubmit(add)
                    if !guests.isEmpty {
                        GlassGroup {
                            ForEach(guests, id: \.address) { guest in
                                HStack(spacing: Space.s3) {
                                    Image(systemName: "envelope").accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: Space.s1) {
                                        Text(guest.address).font(Typeface.tileRow)
                                        Text(guest.status)
                                            .font(Typeface.caption)
                                            .foregroundStyle(Theme.current.textSecondary.color)
                                    }
                                    Spacer(minLength: 0)
                                    Button("Remove \(guest.address)", systemImage: "xmark") { remove(guest) }
                                        .labelStyle(.iconOnly)
                                        .buttonStyle(TextPress())
                                }
                                .frame(minHeight: Metric.headerButton)
                            }
                        }
                    }
                    if let problem {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .font(Typeface.caption)
                            .foregroundStyle(Theme.current.danger.color)
                    }
                    if !guests.isEmpty {
                        HeaderPill(guests.allSatisfy(\.invited) ? "Send update" : "Send invites", isProminent: true, expands: true, action: send)
                            .disabled(sending)
                    }
                }
                .padding(Space.s4)
                .foregroundStyle(Theme.current.textPrimary.color)
            }
            .background(Backdrop())
            .sheetHeader("Guests", close: "Close", isCloseDisabled: sending, onClose: onClose) {
                if sending { ProgressView("Sending…").labelsHidden() }
            }
        }
        .tint(Theme.current.accent.color)
        .interactiveDismissDisabled(sending)
        .task { guests = await model.storedEvent(eventID)?.guests ?? [] }
    }

    private func add() {
        let address = typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !address.isEmpty else { return }
        guard EventGuest.isAddress(address) else { problem = "That isn’t an email address."; return }
        guard guests.count < EventGuest.maxPerEvent else { problem = "An event can have \(EventGuest.maxPerEvent) guests."; return }
        typed = ""
        guard !guests.contains(where: { $0.address == address }) else { return }
        save(guests + [EventGuest(address: address)])
    }

    private func remove(_ guest: EventGuest) {
        save(guests.filter { $0.address != guest.address })
    }

    private func save(_ changed: [EventGuest]) {
        problem = nil
        Task {
            if await model.setGuests(changed, for: eventID) { guests = changed }
            else { problem = "The guest list couldn’t be saved. Try again." }
        }
    }

    private func send() {
        guard !sending else { return }
        sending = true
        problem = nil
        Task {
            problem = await model.sendInvitations(for: eventID)
            guests = await model.storedEvent(eventID)?.guests ?? []
            sending = false
        }
    }
}

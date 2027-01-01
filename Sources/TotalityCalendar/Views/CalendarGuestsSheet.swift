import SwiftUI
import TotalityCore
import TotalityUI

/// Who's invited to one of the person's events. Only Send invites sends anything.
struct CalendarGuestsSheet: View {
    let model: CalendarModel
    /// Nil for an event that isn't saved yet: its guests stay in the draft, and there's nothing to send.
    var eventID: UUID? = nil
    var draftGuests: Binding<[EventGuest]>? = nil
    let onClose: () -> Void
    @State private var guests: [EventGuest] = []
    @State private var typed = ""
    @State private var sending = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: Metric.tileGap) {
                    Label {
                        TextField("Name or email", text: $typed, prompt: .prompt("Name or email"))
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            .keyboardType(.emailAddress)
                            #endif
                            .raisedField()
                            .onSubmit(add)
                    } icon: {
                        Image(systemName: "magnifyingglass")
                    }
                    let people = model.guestSuggestions(typed)
                    if !people.isEmpty {
                        GlassGroup {
                            ForEach(people) { person in
                                Button { pick(person) } label: {
                                    SettingsRow(person.shownName, value: person.emails.first ?? "")
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    if !guests.isEmpty {
                        GlassGroup {
                            ForEach(guests, id: \.address) { guest in
                                HStack(spacing: Space.s3) {
                                    Image(systemName: "envelope").foregroundStyle(Theme.current.blue.color).accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: Space.s1) {
                                        Text(guest.name.isEmpty ? guest.address : guest.name).font(Typeface.tileRow)
                                        Text(guest.name.isEmpty ? guest.status : "\(guest.address) · \(guest.status)")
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
                }
                .padding(Space.s4)
                .foregroundStyle(Theme.current.textPrimary.color)
            }
            // At the foot whatever has scrolled.
            .safeAreaInset(edge: .bottom) {
                if !guests.isEmpty, eventID != nil {
                    HeaderPill(guests.allSatisfy(\.invited) ? "Send update" : "Send invites", isProminent: true, expands: true, action: send)
                        .disabled(sending)
                        .padding(.horizontal, Space.s4)
                        .padding(.bottom, Space.s2)
                        .background(Backdrop())
                }
            }
            .background(Backdrop())
            .sheetHeader("Guests", close: "Close", isCloseDisabled: sending, onClose: onClose) {
                if sending { ProgressView("Sending…").labelsHidden() }
            }
        }
        .tint(Theme.current.accent.color)
        .interactiveDismissDisabled(sending)
        .task {
            if let draftGuests { guests = draftGuests.wrappedValue }
            else if let eventID {
                #if DEBUG
                if let sample = model.sampleGuests(for: eventID) {
                    guests = sample
                    return
                }
                #endif
                guests = await model.storedEvent(eventID)?.guests ?? []
            }
        }
    }

    private func add() {
        let address = typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !address.isEmpty else { return }
        guard EventGuest.isAddress(address) else { problem = "That isn’t an email address."; return }
        invite(EventGuest(address: address))
    }

    private func pick(_ person: KnownPerson) {
        guard let address = person.emails.first, EventGuest.isAddress(address) else { return }
        invite(EventGuest(address: address, name: person.shownName))
    }

    private func invite(_ guest: EventGuest) {
        guard guests.count < EventGuest.maxPerEvent else { problem = "An event can have \(EventGuest.maxPerEvent) guests."; return }
        typed = ""
        guard !guests.contains(where: { $0.address == guest.address }) else { return }
        save(guests + [guest])
    }

    private func remove(_ guest: EventGuest) {
        save(guests.filter { $0.address != guest.address })
    }

    private func save(_ changed: [EventGuest]) {
        problem = nil
        if let draftGuests {
            draftGuests.wrappedValue = changed
            guests = changed
            return
        }
        guard let eventID else { return }
        Task {
            if await model.setGuests(changed, for: eventID) { guests = changed }
            else { problem = "The guest list couldn’t be saved. Try again." }
        }
    }

    private func send() {
        guard !sending, let eventID else { return }
        sending = true
        problem = nil
        Task {
            problem = await model.sendInvitations(for: eventID)
            guests = await model.storedEvent(eventID)?.guests ?? []
            sending = false
        }
    }
}

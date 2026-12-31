import SwiftUI
import TotalityCore
import TotalityUI

/// Sharing when you're busy, free or focusing with one group, and what its members share (approved mockup X12).
struct GroupAvailabilityView: View {
    @Environment(\.peopleFaces) private var faces
    let model: GroupsModel
    let group: Group
    let onDone: () -> Void
    @State private var saving = false

    private var current: Group { model.group(group.room) ?? group }
    private var sharing: AvailabilitySharing? { model.sharing(in: current) }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if model.availabilityFailed.contains(group.room) {
                        StateBanner("Couldn’t update status", systemImage: "exclamationmark.circle")
                        HeaderPill("Try again", isProminent: true, expands: true) { retry() }.disabled(saving)
                    }
                    VStack(spacing: Space.s3) {
                        toggle("Share availability", current.name, isOn: sharing != nil) { save($0 ? AvailabilitySharing() : nil) }
                        if let sharing {
                            toggle("From Calendar", "Busy or free only", isOn: sharing.calendar) {
                                save(AvailabilitySharing(calendar: $0, focus: sharing.focus))
                            }
                            toggle("From Clock focus", "Focus sessions", isOn: sharing.focus) {
                                save(AvailabilitySharing(calendar: sharing.calendar, focus: $0))
                            }
                        }
                    }
                    .disabled(saving)
                    .itemCard()
                    Label("Event titles and notes are never shared. Only busy, free, or focusing leaves your phone, with when it ends, encrypted in the group room.",
                          systemImage: "lock")
                        .labelStyle(.snug)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                    TimelineView(.everyMinute) { context in members(at: context.date) }
                }
                .padding(Space.s4)
            }
            .background(Backdrop().ignoresSafeArea())
            .refreshable { await model.load() }
            .sheetHeader("Availability", close: "Done", onClose: onDone)
        }
    }

    @ViewBuilder
    private func members(at now: Date) -> some View {
        let theme = Theme.current
        let people = model.availability(in: current, at: now)
        if model.agentBoards[group.room] == nil {
            if model.calendarFailures.contains(group.room) {
                StateBanner("Couldn’t load who’s sharing", systemImage: "exclamationmark.circle")
            } else {
                ProgressView("Loading members…").font(Typeface.body).itemCard()
            }
        } else if people.allSatisfy({ $0.status == .hidden }) {
            EmptyCard("No members sharing", systemImage: "clock")
        } else {
            VStack(alignment: .leading, spacing: Space.s2) {
                SectionLabel("What members see")
                ForEach(people, id: \.member.username) { person in
                    HStack(spacing: Space.s3) {
                        MemberFace(person.member.username)
                        VStack(alignment: .leading, spacing: Space.s1) {
                            Text(personName(person.member.username, faces)).font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                            Text(person.status.label(at: now)).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                        }
                        Spacer(minLength: 0)
                    }
                    .itemCard()
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func toggle(_ title: String, _ detail: String, isOn: Bool, set: @escaping (Bool) -> Void) -> some View {
        Toggle(isOn: Binding(get: { isOn }, set: set)) {
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(title).font(Typeface.body).foregroundStyle(Theme.current.textPrimary.color)
                Text(detail).font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
            }
        }
        .toggleStyle(GlassToggleStyle())
    }

    private func retry() {
        guard !saving else { return }
        saving = true
        Task {
            await model.retrySharing(in: current)
            saving = false
        }
    }

    private func save(_ sharing: AvailabilitySharing?) {
        guard !saving else { return }
        saving = true
        Task {
            await model.setSharing(sharing, in: current)
            saving = false
        }
    }
}

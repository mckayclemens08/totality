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

    @State private var ownBusy: [DateInterval]?

    var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s3) {
            ModuleHeader("Who’s free", backTitle: "Done", onBack: onDone) { EmptyView() }
                .padding(.bottom, Space.s1)
            PageScroll {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if model.availabilityFailed.contains(group.room) {
                        StateBanner("Couldn’t update status", systemImage: "exclamationmark.circle")
                        HeaderPill("Try again", isProminent: true, expands: true) { retry() }.disabled(saving)
                    }
                    TimelineView(.everyMinute) { context in members(at: context.date) }
                    VStack(spacing: Space.s3) {
                        toggle("Share when I’m free",
                               sharing?.focus == true ? "They see busy, free or focusing, never titles" : "They see busy or free, never titles",
                               isOn: sharing != nil) { save($0 ? AvailabilitySharing() : nil) }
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
                }
            }
            .refreshable { await model.load() }
            .topScrollFade()
        }
        .headerPageInsets()
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .background(Backdrop().ignoresSafeArea())
        .task {
            let start = AvailabilityHours.start(of: Date())
            ownBusy = await model.busyTimes?(start, start.addingTimeInterval(AvailabilityHours.length))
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
            LazyVStack(spacing: 0) {
                ForEach(people, id: \.member.username) { person in
                    if person.member.username != people.first?.member.username { Divider() }
                    let own = person.member.username == model.ownUsername
                    let hours = AvailabilityHours.cells(person.status, ownBusy: own && sharing?.calendar == true ? ownBusy : nil, now: now)
                    HStack(spacing: Space.s3) {
                        // First names, so the hours get the room. VoiceOver reads the whole name.
                        Text(personName(person.member.username, faces).split(separator: " ").first.map(String.init) ?? person.member.username)
                            .font(Typeface.body).lineLimit(1)
                            .frame(width: 80, alignment: .leading)
                        if person.status == .hidden {
                            Text("Not sharing").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                            Spacer(minLength: 0)
                        } else {
                            HStack(spacing: Space.s1 / 2) {
                                ForEach(hours.indices, id: \.self) { index in cell(hours[index]) }
                            }
                        }
                    }
                    .padding(.vertical, Space.s3)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(personName(person.member.username, faces)), \(person.status.label(at: now))")
                }
            }
            .itemCard()
        }
    }

    /// Dark is busy, pale is free, an outline is not known.
    private func cell(_ busy: Bool?) -> some View {
        let theme = Theme.current
        let shape = RoundedRectangle(cornerRadius: Space.s1)
        return shape
            .fill(busy == true ? theme.textSecondary.color : busy == false ? theme.textPrimary.color.opacity(0.08) : .clear)
            .overlay { if busy == nil { shape.strokeBorder(theme.textPrimary.color.opacity(0.08)) } }
            .frame(maxWidth: .infinity)
            .aspectRatio(1, contentMode: .fit)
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

/// The twelve hours from this one, as far as each person's shared status says. Nothing is guessed past its end.
enum AvailabilityHours {
    static let count = 12
    static let length = TimeInterval(count) * 3600

    static func start(of now: Date) -> Date {
        Calendar.current.dateInterval(of: .hour, for: now)?.start ?? now
    }

    static func cells(_ status: GroupAvailability, ownBusy: [DateInterval]?, now: Date) -> [Bool?] {
        let first = start(of: now)
        return (0..<count).map { index -> Bool? in
            let from = first.addingTimeInterval(TimeInterval(index) * 3600), to = from.addingTimeInterval(3600)
            if status == .hidden { return nil }
            // Your own calendar is on this phone, so your own row is complete.
            if let ownBusy, ownBusy.contains(where: { $0.start < to && from < $0.end }) { return true }
            if let until = status.until, from < until { if case .free = status { return false }; return true }
            return ownBusy == nil ? nil : false
        }
    }
}

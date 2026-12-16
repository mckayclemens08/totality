import SwiftUI
import TotalityCore
import TotalityUI

struct GroupEventEditor: View {
    let model: GroupsModel
    let group: Group
    private let id: UUID
    private let editing: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var start: Date
    @State private var end: Date
    @State private var allDay: Bool
    @State private var place: String
    @State private var reference: ContentRef?
    @State private var minutes: Int?
    @State private var ask: Bool
    @State private var documents: [ContentRef] = []
    @State private var saving = false
    @State private var problem: String?

    init(model: GroupsModel, group: Group, date: Date = .now, item: GroupCalendar.Item? = nil) {
        self.model = model
        self.group = group
        id = item?.id ?? UUID()
        editing = item != nil
        let post = item?.post
        let now = Date.now
        let clock = Calendar.current.dateComponents([.hour, .minute], from: now)
        let begin = post?.begins ?? Calendar.current.date(bySettingHour: clock.hour ?? 9, minute: clock.minute ?? 0,
                                                         second: 0, of: date) ?? date
        let finish = post?.ends ?? begin.addingTimeInterval(3600)
        _title = State(initialValue: post?.title ?? "")
        _start = State(initialValue: begin)
        _end = State(initialValue: post?.allDay == true ? finish.addingTimeInterval(-1) : finish)
        _allDay = State(initialValue: post?.allDay ?? false)
        _place = State(initialValue: post?.place ?? "")
        _reference = State(initialValue: post?.reference)
        _minutes = State(initialValue: post?.remindMinutes)
        _ask = State(initialValue: post?.askAnswers ?? true)
    }

    private var post: CalendarPost {
        let location = place.trimmingCharacters(in: .whitespacesAndNewlines)
        let calendar = Calendar.current
        let lastDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: end)) ?? end
        let finish = allDay ? AllDayDate.wire(lastDay, in: calendar) : end
        let link = reference.flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) }
        return CalendarPost(kind: .event, id: id, title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                            start: allDay ? AllDayDate.wire(start, in: calendar) : start, end: finish, allDay: allDay,
                            place: location.isEmpty ? nil : location, link: link, remindMinutes: minutes, askAnswers: ask)
    }

    var body: some View {
        VStack(spacing: Space.s3) {
            ModuleHeader(editing ? "Edit event" : "New event", backTitle: "Back", onBack: { dismiss() }) {
                HeaderPill("Save", isProminent: true) { save() }.disabled(saving || !post.valid)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    TextField("", text: $title, prompt: placeholder("Title")).font(Typeface.headline).raisedField()
                    Toggle("All day", isOn: $allDay)
                    DatePicker("Starts", selection: $start, displayedComponents: allDay ? [.date] : [.date, .hourAndMinute])
                        .onChange(of: start) { old, new in
                            end = new.addingTimeInterval(max(end.timeIntervalSince(old), 0))
                        }
                    DatePicker("Ends", selection: $end, displayedComponents: allDay ? [.date] : [.date, .hourAndMinute])
                    TextField("", text: $place, prompt: placeholder("Place")).raisedField()
                    links
                    Picker("Reminder", selection: $minutes) {
                        Text("None").tag(Int?.none)
                        ForEach(AlertOffset.presets(allDay: allDay), id: \.self) { offset in
                            Text(AlertOffset.name(offset, allDay: allDay)).tag(Optional(offset))
                        }
                    }
                    .onChange(of: allDay) {
                        if let minutes, !AlertOffset.presets(allDay: allDay).contains(minutes) { self.minutes = nil }
                    }
                    Toggle("Ask for RSVPs", isOn: $ask)
                    if let problem { StateBanner(problem, systemImage: "exclamationmark.circle") }
                }
                .font(Typeface.body)
                .itemCard()
            }
            .scrollClipDisabled()
        }
        .padding(Space.s4)
        .foregroundStyle(Theme.current.textPrimary.color)
        .tint(Theme.current.accent.color)
        .background(Backdrop().ignoresSafeArea())
        .interactiveDismissDisabled(saving)
        .task {
            documents = (try? await model.documents?.attachable())?.filter { $0.kind == .note } ?? []
        }
    }

    private var links: some View {
        Menu {
            if reference != nil { Button("Remove link") { reference = nil } }
            ForEach(model.channels(of: group).filter { $0.kind == .text }) { channel in
                Button("#" + channel.name) {
                    reference = ContentRef(module: .messages, kind: .post, id: UUID(),
                                           keyRef: .room(roomID: channel.room, eventID: "$channel"),
                                           preview: .init(title: "#" + channel.name))
                }
            }
            ForEach(documents, id: \.id) { document in
                Button(document.preview.title) { reference = document }
            }
        } label: {
            Label(reference?.preview.title ?? "Link a document or channel", systemImage: "link")
        }
    }

    private func save() {
        let event = post
        saving = true
        Task {
            defer { saving = false }
            do {
                try await model.send(event, in: group)
                dismiss()
            } catch { problem = GroupsModel.describe(error) }
        }
    }
}

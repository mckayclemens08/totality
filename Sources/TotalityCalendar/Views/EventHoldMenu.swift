import SwiftUI
import TotalityCore
import TotalityUI

/// Holding an event: call, make a task or an alarm from it, send it, or delete it, without opening it.
private struct EventHoldMenu: ViewModifier {
    let entry: CalendarEntry
    let model: CalendarModel
    @State private var deleting = false
    @State private var taskDraft: TaskDraft?
    @State private var alarmDraft: AlarmDraft?
    @State private var chatShare: ShareRequest?
    @State private var notice: String?
    @State private var callName: String?
    @Environment(\.calendarCalls) private var calls
    @Environment(\.chatSharePresenter) private var chatSharePresenter

    private var occurrence: EventOccurrence? {
        if case .own(let occurrence) = entry.source { occurrence } else { nil }
    }

    /// Only what a person can hold: their own events and device ones, never another module's.
    private var isEvent: Bool {
        if case .linked = entry.source { false } else { true }
    }

    func body(content: Content) -> some View {
        if isEvent {
            content
                .contextMenu { menu }
                .task(id: occurrence?.event.callRoomID) {
                    if let room = occurrence?.event.callRoomID { callName = await calls?.check(room).person }
                }
                .addToTasksSheet($taskDraft, maker: model.taskMaker) { made in notice = made.line }
                .setAlarmSheet($alarmDraft, maker: model.alarmMaker) { made in notice = made.line }
                .chatShareSheet(item: $chatShare)
                .sheet(isPresented: $deleting) {
                    if let occurrence {
                        CalendarDeleteSheet(
                            title: entry.title, repeats: occurrence.event.repeatRule != nil,
                            hasGuests: !CalendarModel.invitedGuests(occurrence.event).isEmpty,
                            onDelete: { scope, tellGuests in
                                deleting = false
                                Task {
                                    if tellGuests { notice = await model.deleteTellingGuests(occurrence, scope: scope) }
                                    else { await model.delete(occurrence, scope: scope) }
                                }
                            },
                            onClose: { deleting = false }
                        )
                    }
                }
                .alert("Calendar", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                    Button("OK", role: .cancel) { notice = nil }
                } message: {
                    Text(notice ?? "")
                }
        } else {
            content
        }
    }

    @ViewBuilder private var menu: some View {
        if let calls, let roomID = occurrence?.event.callRoomID {
            Button(callName.map { "Call \($0.split(separator: " ").first.map(String.init) ?? $0)" } ?? "Call", systemImage: "phone") {
                Task { _ = await calls.dial(entry.id, roomID) }
            }
        }
        if model.taskMaker != nil {
            Button("Add to Tasks", systemImage: "checklist") { taskDraft = entry.taskDraft(in: model.display) }
        }
        if model.alarmMaker != nil, !entry.isAllDay, entry.start > model.currentDate {
            Button("Set an alarm", systemImage: "alarm") {
                let early = entry.start.addingTimeInterval(-3600)
                alarmDraft = AlarmDraft(
                    label: entry.title, fireDate: early > model.currentDate ? early : entry.start,
                    source: TaskSource(module: .calendar, itemID: entry.id, title: entry.title)
                )
            }
        }
        if chatSharePresenter != nil {
            Button("Send", systemImage: "square.and.arrow.up") {
                let day = model.written(entry.start, Date.FormatStyle(date: .complete, time: .omitted))
                let time = entry.isAllDay ? "All day" : model.written(entry.start, Date.FormatStyle(date: .omitted, time: .shortened))
                chatShare = entry.messageShare(date: day, time: time, zone: model.display.timeZone)
            }
        }
        if occurrence != nil {
            Button("Delete", systemImage: "trash", role: .destructive) { deleting = true }
        }
    }
}

extension View {
    func eventHoldMenu(_ entry: CalendarEntry, model: CalendarModel) -> some View {
        modifier(EventHoldMenu(entry: entry, model: model))
    }
}

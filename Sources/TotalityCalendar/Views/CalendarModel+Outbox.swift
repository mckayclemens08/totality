import Foundation
import TotalityCore

extension CalendarModel: OutboxSource {
    public var outboxItems: [OutboxItem] {
        queuedGoogle.map { change in
            let title = change.title.isEmpty ? "Untitled event" : change.title
            return OutboxItem(
                id: change.id.uuidString, module: .calendar, title: change.isDelete ? "Delete \(title)" : title,
                detail: change.problem ?? "Google Calendar · \(change.calendarTitle)",
                state: change.problem == nil ? .waiting : .failed, canRetry: change.problem != nil, canCancel: true,
                place: change.calendarTitle
            )
        }
    }

    public func retryOutbox(_ id: String) async {
        guard let id = UUID(uuidString: id) else { return }
        await retryQueuedGoogle(id)
    }

    public func cancelOutbox(_ id: String) async {
        guard let id = UUID(uuidString: id) else { return }
        await cancelQueuedGoogle(id)
    }

    public func reviewOutbox(_ id: String) -> Bool { false }
}

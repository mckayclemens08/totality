import Foundation
import TotalityCore

/// Trip templates (app-wide mockup, screens 21–22). Creating a trip makes a Calendar event and the packing
/// list in Tasks, through makers the app hands over, after the person reviews it.
extension HikingModel {
    public func loadTemplates() async {
        guard let log else {
            templatesState = .failed
            return
        }
        allTemplates = await log.templates()
        unreadableTemplates = await log.unreadableTemplateCount()
        templatesState = .ready
    }

    /// Whether a task's Hiking link still points at something here: a trip template, a hike or a saved trail.
    public func hasItem(_ itemID: String) -> Bool {
        if itemID.hasPrefix(TripTemplate.itemPrefix) {
            let id = UUID(uuidString: String(itemID.dropFirst(TripTemplate.itemPrefix.count)))
            return templates.contains { $0.id == id }
        }
        if let id = UUID(uuidString: itemID) { return hikes.contains { $0.id == id } }
        return trail(itemID) != nil
    }

    @discardableResult
    public func saveTemplate(_ template: TripTemplate) async -> Bool {
        guard let log else { return false }
        var clean = template.cleaned
        clean.updatedAt = now()
        do {
            try await log.save(clean)
            allTemplates = await log.templates()
            return true
        } catch {
            notice = "That template couldn't be saved. Try again."
            return false
        }
    }

    public func deleteTemplate(_ template: TripTemplate) async {
        guard let log else { return }
        do {
            try await log.delete(template: template.id)
            allTemplates = await log.templates()
        } catch {
            notice = "That template couldn't be deleted."
        }
    }

    /// Makes what's still missing from a trip: the event, then each packing item not yet made.
    public func createTrip(_ plan: TripPlan, after progress: TripProgress = TripProgress(), with group: String? = nil) async -> TripProgress {
        var progress = progress
        progress.eventFailed = false
        progress.packingFailed = false
        progress.missingCalendar = false
        progress.missingTasks = false
        let template = plan.template
        if !progress.eventSaved {
            if group != nil ? groupHiking != nil : eventMaker != nil {
                let units = units
                let route = [template.trailName, template.trailMetres.map { units.distance($0) }].compactMap { $0 }.joined(separator: " · ")
                let event = EventPlan(title: template.displayName, start: plan.start, end: plan.end, location: template.trailName ?? "",
                                      notes: route.isEmpty ? "" : "Hiking · " + route)
                do {
                    if let group {
                        try await groupHiking?.makeGroupEvent(event, id: progress.eventID, in: group)
                    } else {
                        try await eventMaker?.makeEvent(event)
                    }
                    progress.eventSaved = true
                } catch {
                    progress.eventFailed = true
                }
            } else {
                progress.missingCalendar = true
            }
        }
        if progress.packed.count < template.packing.count {
            if let taskMaker {
                let source = TaskSource(module: .hiking, itemID: TripTemplate.itemPrefix + template.id.uuidString, title: template.displayName)
                for (index, item) in template.packing.enumerated() where !progress.packed.contains(index) {
                    do {
                        _ = try await taskMaker.makeTask(TaskDraft(title: item, source: source, due: plan.packingDue))
                        progress.packed.insert(index)
                    } catch {
                        progress.packingFailed = true
                    }
                }
            } else {
                progress.missingTasks = true
            }
        }
        return progress
    }
}

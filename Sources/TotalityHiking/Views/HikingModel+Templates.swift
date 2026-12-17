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
        templates = await log.templates()
        templatesState = .ready
    }

    @discardableResult
    public func saveTemplate(_ template: TripTemplate) async -> Bool {
        guard let log else { return false }
        var clean = template.cleaned
        clean.updatedAt = now()
        do {
            try await log.save(clean)
            templates = await log.templates()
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
            templates = await log.templates()
        } catch {
            notice = "That template couldn't be deleted."
        }
    }

    /// Makes what's still missing from a trip: the event, then each packing item not yet made.
    public func createTrip(_ plan: TripPlan, after progress: TripProgress = TripProgress()) async -> TripProgress {
        var progress = progress
        progress.eventFailed = false
        progress.packingFailed = false
        progress.missingCalendar = false
        progress.missingTasks = false
        let template = plan.template
        if !progress.eventSaved {
            if let eventMaker {
                let units = units
                let route = [template.trailName, template.trailMetres.map { units.distance($0) }].compactMap { $0 }.joined(separator: " · ")
                let event = EventPlan(title: template.displayName, start: plan.start, end: plan.end, location: template.trailName ?? "",
                                      notes: route.isEmpty ? "" : "Hiking · " + route)
                do {
                    try await eventMaker.makeEvent(event)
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
                let source = TaskSource(module: .hiking, itemID: template.trailID ?? "", title: template.displayName)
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

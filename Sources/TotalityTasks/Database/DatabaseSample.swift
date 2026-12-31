#if DEBUG
import Foundation
import TotalityCore

/// The made-up "Garden plan" behind the database pictures. It lives in memory and is never posted.
public enum DatabaseSample {
    public static func gardenHistory(now: Date = Date()) throws -> SharedRoomHistory {
        let name = DBProperty(name: "Name", kind: .text)
        let status = DBProperty(name: "Status", kind: .select, options: ["Thirsty", "Planted", "Done"])
        let bed = DBProperty(name: "Bed", kind: .text)
        let who = DBProperty(name: "Who", kind: .person)
        let start = DBProperty(name: "Start", kind: .date)
        let date = DBProperty(name: "Date", kind: .date)
        let link = DBProperty(name: "Link", kind: .link)
        let view = DBView(name: "All plants", layout: .table, dateProperty: date.id, startProperty: start.id)
        let schema = DBSchema(title: "Garden plan", properties: [name, status, bed, who, start, date, link], views: [view])
        func day(_ offset: Int) -> String { DBDay.text(Calendar.current.date(byAdding: .day, value: offset, to: now) ?? now) }
        let plants: [(String, String, String, Int?)] = [("Tomatoes", "Thirsty", "dana", 0), ("Garlic", "Planted", "mckay", -2),
                                                       ("Runner beans", "Done", "dana", 3), ("Kale", "Planted", "mckay", 1),
                                                       ("Thyme", "Planted", "dana", nil)]
        let rows = plants.enumerated().map { index, plant in
            var values = [name.id.uuidString: plant.0, status.id.uuidString: plant.1, bed.id.uuidString: "Bed 2",
                          who.id.uuidString: plant.2]
            if let offset = plant.3 {
                values[start.id.uuidString] = day(offset - 3)
                values[date.id.uuidString] = day(offset)
            }
            return DBRow(order: Double(index + 1), values: values)
        }
        let docID = UUID()
        let volunteer = DBForm(title: "Volunteer sign-up", fields: [DBForm.Field(property: name.id, required: true),
                                                                   DBForm.Field(property: date.id, required: false)])
        // Its one question's property is gone, so it's paused.
        let requests = DBForm(title: "Plant requests", fields: [DBForm.Field(property: UUID(), required: false)])
        let posts = [DatabasePost(kind: .doc, docID: docID, schema: schema), DatabasePost(kind: .dbRows, docID: docID, rows: rows),
                     DatabasePost(kind: .dbForm, docID: docID, form: volunteer), DatabasePost(kind: .dbForm, docID: docID, form: requests),
                     DatabasePost(kind: .dbRow, docID: docID, row: rows[0], formID: volunteer.id)]
        var events: [SharedRoomEvent] = [.roles(["mckay": 100, "Dana": 75])]
        for (index, post) in posts.enumerated() {
            events.append(.post(id: "garden\(index)", sender: "mckay", date: now, body: try post.encoded()))
        }
        return SharedRoomHistory(events: events,
                                 members: [SharedRoomMember(username: "mckay", role: .owner), SharedRoomMember(username: "Dana", level: 75)],
                                 isEncrypted: true)
    }

    /// Made-up rules and what they ran, for a picture. Never saved and never run.
    public static func gardenRules(docID: UUID, schema: DBSchema, now: Date = Date()) -> (rules: [DBAutomation], runs: [DBAutomationRun]) {
        let status = schema.properties.first { $0.kind == .select }?.id ?? UUID()
        func rule(_ name: String, _ trigger: DBAutomation.Trigger) -> DBAutomation {
            DBAutomation(name: name, docID: docID, property: status, value: "Thirsty", channelRoom: "!garden:preview.invalid",
                         channelName: "garden", template: "{Name} is thirsty.", trigger: trigger,
                         schedule: trigger == .schedule ? DBSchedule() : nil, changeTo: trigger == .button ? "Planted" : nil)
        }
        let rules = [rule("When Status is Thirsty, tell garden", .rowChange), rule("Every day, list what’s thirsty", .schedule),
                     rule("Watered today", .button)]
        let run = DBAutomationRun(id: UUID(), rule: rules[0].id, row: UUID(), rowTitle: "Tomatoes", date: now,
                                  change: "", post: "Tomatoes is thirsty.", status: .posted)
        return (rules, [run])
    }
}
#endif

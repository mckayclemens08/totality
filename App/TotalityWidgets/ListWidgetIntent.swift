import AppIntents
import TotalityCore
import WidgetKit

enum WidgetModule: String, AppEnum {
    case tasks, groups

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Module"
    static let caseDisplayRepresentations: [WidgetModule: DisplayRepresentation] = [
        .tasks: "Tasks",
        .groups: "Groups",
    ]
}

/// A task list the widget can show, from the sealed snapshot.
struct TaskListEntity: AppEntity {
    let id: String
    let name: String

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "List"
    static let defaultQuery = TaskListQuery()
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct TaskListQuery: EntityQuery {
    private var all: [TaskListEntity] {
        guard case .ready(let snapshot) = WidgetData.read() else { return [] }
        return snapshot.lists.map { TaskListEntity(id: $0.id, name: $0.name) }
    }

    func entities(for identifiers: [String]) async throws -> [TaskListEntity] {
        all.filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [TaskListEntity] { all }

    func defaultResult() async -> TaskListEntity? { all.first }
}

/// A group the widget can show, from the sealed snapshot.
struct GroupEntity: AppEntity {
    let id: String
    let name: String

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Group"
    static let defaultQuery = GroupQuery()
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct GroupQuery: EntityQuery {
    private var all: [GroupEntity] {
        guard case .ready(let snapshot) = WidgetData.read() else { return [] }
        return snapshot.groups.map { GroupEntity(id: $0.id, name: $0.name) }
    }

    func entities(for identifiers: [String]) async throws -> [GroupEntity] {
        all.filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [GroupEntity] { all }

    func defaultResult() async -> GroupEntity? { all.first }
}

/// Edit widget (mockup screen 18). Counts only, and hidden while locked, until the person turns content on.
struct ListWidgetIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Edit widget"
    static let description = IntentDescription("Totality keeps a copy of the latest widget data on this iPhone.")

    @Parameter(title: "Module", default: .tasks)
    var module: WidgetModule

    @Parameter(title: "List")
    var list: TaskListEntity?

    @Parameter(title: "Group")
    var group: GroupEntity?

    /// Off shows counts only.
    @Parameter(title: "Show content", default: false)
    var showContent: Bool

    @Parameter(title: "Hide while locked", default: true)
    var hideWhileLocked: Bool

    static var parameterSummary: some ParameterSummary {
        When(\.$module, .equalTo, WidgetModule.tasks) {
            Summary {
                \.$module
                \.$list
                \.$showContent
                \.$hideWhileLocked
            }
        } otherwise: {
            Summary {
                \.$module
                \.$group
                \.$showContent
                \.$hideWhileLocked
            }
        }
    }
}

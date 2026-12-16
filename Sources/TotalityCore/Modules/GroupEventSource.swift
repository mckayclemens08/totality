import Foundation

public struct GroupLayer: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let visible: Bool

    public init(id: String, name: String, visible: Bool) {
        self.id = id
        self.name = name
        self.visible = visible
    }
}

/// A read-only overlay. These items never enter a calendar store or an external provider.
@MainActor public protocol GroupEventSource: AnyObject, Sendable {
    var groupLayers: [GroupLayer] { get }
    func setVisible(_ visible: Bool, group: String)
    func groupEvents(from start: Date, to end: Date) -> [AgendaItem]
    func openGroupChannel(_ ref: ContentRef, in group: String) -> Bool
}

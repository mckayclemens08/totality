import Foundation
import SwiftUI
import TotalityHiking
import TotalityCore
import TotalityGroups
import TotalityMessages
import TotalityTasks
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Keeps the widgets' sealed snapshot current. Writes come a moment after the last change, and only when
/// something the widgets show is different.
@MainActor
enum WidgetSetup {
    private static var pending: Task<Void, Never>?

    static func schedule(tasks: TasksModel?, messages: MessagesModel, groups: GroupsModel?) {
        pending?.cancel()
        // The account these models belong to now; a write for an account that has since changed is dropped.
        guard let account = SharedContainer.signedInAccount else { return }
        pending = Task { [weak tasks, weak groups, weak messages] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let messages else { return }
            write(tasks: tasks, messages: messages, groups: groups, for: account)
        }
    }

    /// On sign-out or a change of account.
    static func cancel() {
        pending?.cancel()
        pending = nil
    }

    static func write(tasks: TasksModel?, messages: MessagesModel, groups: GroupsModel?, for account: String) {
        guard let store = WidgetStore.shared, SharedContainer.signedInAccount == account else { return }
        // Until Tasks has opened, the counts would read zero: wait rather than show a wrong empty list.
        guard let tasks, tasks.phase == .ready else { return }
        let snapshot = WidgetSnapshot(
            account: account, updatedAt: Date(), tasksToday: tasks.widgetTodayCount,
            unreadMessages: messages.chats.reduce(0) { $0 + $1.unread },
            lists: tasks.widgetLists(), groups: groups?.widgetGroups ?? []
        )
        if case .ready(let old) = store.read(account: account), old.sameContent(as: snapshot) { return }
        try? store.write(snapshot)
        reload()
    }

    nonisolated static func reload() {
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }
}

/// Links the widgets open: `totality://open/<module>` and `totality://tasks/new?list=<id>`.
enum WidgetLink: Equatable {
    case open(ModuleID, item: String?)
    case newTask(list: UUID?)

    init?(_ url: URL) {
        guard url.scheme == "totality" else { return nil }
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let item = parts?.queryItems?.first { $0.name == "item" }?.value
        let path = url.path.split(separator: "/").map(String.init)
        switch (url.host, path.first) {
        case ("open", let module?):
            guard let id = ModuleID(rawValue: module), [.tasks, .messages, .groups, .hiking, .clock].contains(id) else { return nil }
            self = .open(id, item: item)
        case ("tasks", "new"):
            self = .newTask(list: parts?.queryItems?.first { $0.name == "list" }?.value.flatMap(UUID.init))
        default:
            return nil
        }
    }
}

/// Widgets follow what Tasks, Messages and Groups show; the hike card follows the recording.
struct WidgetFollower: ViewModifier {
    let tasks: TasksModel?
    let messages: MessagesModel
    let groups: GroupsModel?
    let hiking: HikingModel?

    func body(content: Content) -> some View {
        content
            .onChange(of: tasks?.tasks) { schedule() }
            .onChange(of: tasks?.phase == .ready) { schedule() }
            .onChange(of: messages.chats) { schedule() }
            .onChange(of: groups?.widgetGroups) { schedule() }
            #if os(iOS)
            .onChange(of: hiking?.recording) { HikeActivitySetup.follow(hiking) }
            #endif
    }

    private func schedule() { WidgetSetup.schedule(tasks: tasks, messages: messages, groups: groups) }
}

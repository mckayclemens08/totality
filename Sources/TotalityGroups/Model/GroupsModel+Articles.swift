import Foundation
import TotalityCore

/// A group's Articles page as this phone last saw it.
struct GroupArticles: Equatable {
    enum Phase: Equatable { case loading, off, on, failed(String) }

    var phase = Phase.loading
    /// The page while it's on. Its owner alone changes it.
    var status: GroupPageStatus?
    /// Who may publish besides the owner, for the owner alone.
    var publishers: Set<String> = []
    var published: [GroupPageArticle] = []

    /// Whether this person may take any of the group's articles down.
    var mayTakeDown: Bool { status?.mayPublish == true }
}

/// Articles from a group (docs/group-articles-design.md). The server decides who may publish and checks it on every
/// article. It can't read the group's roles, so the owner's phone tells it: this keeps the page's name, its list and
/// its owner in step with the group.
extension GroupsModel {
    /// How long a page that needed nothing is left alone, unless something about the group changes.
    private static let pageRest: TimeInterval = 600

    /// Shown on the Settings row, once known.
    func articlesValue(for group: Group) -> String? {
        switch articlePages[group.room]?.phase {
        case .off?: "Off"
        case .on?: "On"
        default: group.articlesPage == nil ? "Off" : nil
        }
    }

    /// The admins the owner can let publish. Someone still invited isn't one yet.
    func possiblePublishers(in group: Group) -> [GroupMember] {
        group.members.filter { $0.role == .admin && !$0.isInvited }
    }

    // MARK: The page

    func loadArticles(in shown: Group) async {
        let group = group(shown.room) ?? shown
        guard let groupPages else {
            articlePages[group.room] = GroupArticles(phase: .failed(GroupPageError.unavailable.localizedDescription))
            return
        }
        guard let page = group.articlesPage else {
            articlePages[group.room] = GroupArticles(phase: .off)
            return
        }
        do {
            guard let status = try await groupPages.status(of: [page])[page] else {
                articlePages[group.room] = GroupArticles(phase: .off)
                return
            }
            let published = try await groupPages.articles(of: page)
            var publishers = Set<String>()
            if status.isOwner { publishers = Set(try await groupPages.publishers(of: page).map { $0.lowercased() }) }
            articlePages[group.room] = GroupArticles(phase: .on, status: status, publishers: publishers, published: published)
        } catch is CancellationError {
            return
        } catch {
            // What was there stays on screen, with why it isn't up to date.
            if articlePages[group.room]?.phase == .on {
                notice = Self.describePage(error)
            } else {
                articlePages[group.room] = GroupArticles(phase: .failed(Self.describePage(error)))
            }
        }
    }

    /// The page is made on the server first, then the group's encrypted room is told its ID. If the room can't be told,
    /// the page goes again, so none is left that nobody can find.
    @discardableResult
    func turnOnArticles(in shown: Group) async -> Bool {
        await changePage(of: shown) { group, service in
            if let page = group.articlesPage, try await service.status(of: [page])[page] != nil { return }
            let page = try await service.create(name: group.name)
            do {
                try await self.rooms.post(GroupPost.articles(page).encoded(), to: group.room)
            } catch {
                try? await service.turnOff(page)
                throw error
            }
        }
    }

    /// Takes every one of the group's articles down. Only then is the room told, so a page that's still up is never lost.
    @discardableResult
    func turnOffArticles(in shown: Group) async -> Bool {
        await changePage(of: shown) { group, service in
            guard let page = group.articlesPage else { return }
            try await service.turnOff(page)
            self.settledPages[page] = nil
            // The server having no such page is what counts. The room catches up when it can.
            try? await self.rooms.post(GroupPost.articles(nil).encoded(), to: group.room)
        }
    }

    @discardableResult
    func setMayPublish(_ member: GroupMember, _ may: Bool, in shown: Group) async -> Bool {
        let name = member.username.lowercased()
        return await changePage(of: shown) { group, service in
            guard let page = group.articlesPage else { return }
            // They may have stopped being an admin since the screen was drawn.
            guard !may || self.possiblePublishers(in: group).contains(where: { $0.username.lowercased() == name }) else {
                throw SharedRoomError.failed("Only an admin can publish as \(group.name).")
            }
            try await service.setPublisher(name, may, on: page)
        }
    }

    @discardableResult
    func takeDown(_ article: GroupPageArticle, in shown: Group) async -> Bool {
        guard let groupPages, let page = (group(shown.room) ?? shown).articlesPage else { return false }
        notice = nil
        do {
            try await groupPages.takeDown(article.id, from: page)
        } catch {
            notice = Self.describePage(error)
            return false
        }
        await loadArticles(in: shown)
        return true
    }

    /// A change only the owner makes, on the group as its room has it now.
    private func changePage(of shown: Group, _ change: @MainActor (Group, any GroupPageService) async throws -> Void) async -> Bool {
        guard let groupPages else { return false }
        guard !isWorking else { return false }
        notice = nil
        guard let group = await current(shown) else { return false }
        guard ownRole(in: group) == .owner else {
            notice = "Only the owner can change this."
            return false
        }
        // The new owner's copy could miss it, and the page is on its way to them.
        guard group.handover?.phase != .moving else {
            notice = "\(group.name) is moving to its new owner. Try again when it has."
            return false
        }
        isWorking = true
        var isDone = true
        do {
            try await change(group, groupPages)
        } catch {
            notice = Self.describePage(error)
            isDone = false
        }
        isWorking = false
        await load()
        await loadArticles(in: shown)
        return isDone
    }

    static func describePage(_ error: any Error) -> String {
        (error as? GroupPageError)?.localizedDescription ?? describe(error)
    }

    // MARK: Publish as

    /// The groups to offer when an article is published: the ones where you're the owner or an admin, each with whether
    /// you may publish as it now.
    public func articleGroups() async throws -> [ArticleGroupChoice] {
        let mine = groups.filter { ownRole(in: $0)?.manages == true }
        guard let groupPages, !mine.isEmpty else { return [] }
        let status: [UUID: GroupPageStatus]
        do {
            status = try await groupPages.status(of: mine.compactMap(\.articlesPage))
        } catch GroupPageError.unavailable {
            return []
        }
        return mine.map { group in
            let isOwner = ownRole(in: group) == .owner
            let role = isOwner ? "Owner" : "Admin"
            let owner = group.owner.map { shownFirstName?($0) ?? "@\($0)" } ?? "The owner"
            guard let page = group.articlesPage, let status = status[page] else {
                return ArticleGroupChoice(
                    id: group.room, name: group.name,
                    detail: isOwner ? "Articles are off. Turn them on in the group’s settings." : "Articles are off. \(owner) can turn them on.",
                    group: nil)
            }
            guard status.mayPublish else {
                return ArticleGroupChoice(id: group.room, name: group.name, detail: "\(owner) chooses who can publish.", group: nil)
            }
            // The name readers will see is the server's, which follows the group's.
            return ArticleGroupChoice(id: group.room, name: group.name, detail: role, group: ArticleGroup(page: page, name: status.name))
        }
    }

    /// The group a doc is in, to start an article from it with that group chosen. Nil when you can't publish as it.
    public func articleGroup(ofDoc room: String) async -> ArticleGroup? {
        guard let group = groups.first(where: { $0.docs.contains { $0.room == room } }) else { return nil }
        return try? await articleGroups().first { $0.id == group.room }?.group
    }

    // MARK: Keeping the page in step

    /// Runs after each load, on the phone of whoever owns a page or is to own it. Each step says how things should be, so
    /// doing it again, or on two phones at once, changes nothing.
    func settlePages() async {
        guard !closed, phase == .ready, !settlingPages, let groupPages, let own = ownUsername?.lowercased() else { return }
        settlingPages = true
        defer { settlingPages = false }
        let due = groups.filter { group in
            guard let page = group.articlesPage, !stale.contains(group.room), !group.listingIncomplete else { return false }
            guard let last = settledPages[page], last.seen == Self.pageLook(of: group) else { return true }
            return last.at.addingTimeInterval(Self.pageRest) < .now
        }
        guard !due.isEmpty, let status = try? await groupPages.status(of: due.compactMap(\.articlesPage)) else { return }
        for group in due {
            guard !closed, let page = group.articlesPage else { return }
            do {
                if let status = status[page] { try await settle(status, for: group, own: own, groupPages) }
                settledPages[page] = (Self.pageLook(of: group), .now)
            } catch {
                // Tried again at the next load.
            }
        }
    }

    /// Everything about a group that its page depends on.
    private static func pageLook(of group: Group) -> Int {
        var hasher = Hasher()
        hasher.combine(group.room)
        hasher.combine(group.name)
        hasher.combine(group.owner)
        hasher.combine(group.handover?.phase)
        hasher.combine(group.handover?.heir)
        hasher.combine(Set(group.members.filter { $0.role == .admin && !$0.isInvited }.map { $0.username.lowercased() }))
        return hasher.finalize()
    }

    private func settle(_ status: GroupPageStatus, for group: Group, own: String, _ service: any GroupPageService) async throws {
        let owner = group.owner?.lowercased()
        var isMine = status.isOwner
        // The group is this person's now, which this phone shows only once the move is finished.
        if !isMine, status.isOfferedToMe, owner == own {
            try await service.accept(status.id)
            isMine = true
        }
        guard isMine else { return }
        // Whose page it should be: the person the group is moving or has moved to, or whoever owns it. This phone may
        // still show the old group for a while after the move is finished.
        let hasLeft = group.handover?.phase == .moving || group.handover?.phase == .finished
        let next = hasLeft ? group.handover?.heir?.lowercased() : owner
        guard let next, next == own else {
            if let next, status.nextOwner?.lowercased() != next { try await service.offer(status.id, to: next) }
            return
        }
        // A handover that came to nothing.
        if status.isOwner, status.nextOwner != nil { try await service.offer(status.id, to: nil) }
        if status.name != GroupPageName.clean(group.name) { try await service.rename(status.id, to: group.name) }
        let admins = Set(possiblePublishers(in: group).map { $0.username.lowercased() })
        for person in try await service.publishers(of: status.id) where !admins.contains(person.lowercased()) {
            try await service.setPublisher(person, false, on: status.id)
        }
        if articlePages[group.room] != nil { await loadArticles(in: group) }
    }

    /// Says on the server who may take the page over, as part of letting a new owner in. It's this owner's until they do.
    func offerPage(_ page: UUID, to heir: String) async {
        guard let groupPages, let status = try? await groupPages.status(of: [page])[page],
              status.isOwner, status.nextOwner?.lowercased() != heir else { return }
        try? await groupPages.offer(page, to: heir)
    }
}

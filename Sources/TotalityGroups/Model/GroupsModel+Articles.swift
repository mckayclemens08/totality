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
    /// The group is this person's now, and its page is still with the owner before them.
    var waitsFor: String?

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

    // MARK: Whose page it is

    enum PagePlace {
        case here, earlier, elsewhere
        /// This phone can't tell yet, so nothing is changed or deleted on a guess.
        case unsettled
    }

    /// Whether the page's owner made it for this group, or for the one this was handed over from. A group can name any
    /// page it has heard of. One made for another group is never offered, renamed, listed or published to from here.
    func place(of status: GroupPageStatus, for group: Group) async -> PagePlace {
        guard let ref = group.articles, ref.page == status.id else { return .elsewhere }
        if ref.binding(to: group.room) == status.binding { return .here }
        var room = group.room, seen: Set = [group.room]
        while true {
            let before: String
            if let follow = follows[room], follow.isDone {
                before = follow.old
            } else {
                // A handover this phone never checked, or no longer has. The room says what it follows.
                do {
                    guard let said = try await rooms.predecessor(of: room) else { return .elsewhere }
                    before = said
                } catch {
                    return .unsettled
                }
                // Whoever made a room can say anything there. It's proof only when that was this account.
                guard room == group.room, ownRole(in: group) == .owner else { return .unsettled }
            }
            if ref.binding(to: before) == status.binding { return .earlier }
            guard seen.insert(before).inserted else { return .unsettled }
            room = before
        }
    }

    private static func unsettled(_ group: Group) -> String {
        "Totality can’t tell yet whose page \(group.name)’s articles are on. Try again later."
    }

    /// The group's page on the server, or nil if it has none. Throws when this phone can't tell.
    private func page(of group: Group, _ service: any GroupPageService) async throws -> (status: GroupPageStatus, place: PagePlace)? {
        guard let ref = group.articles, let status = try await service.status(of: [ref.page])[ref.page] else { return nil }
        let found = await place(of: status, for: group)
        guard found != .unsettled else { throw SharedRoomError.failed(Self.unsettled(group)) }
        return found == .elsewhere ? nil : (status, found)
    }

    /// The same, where only its owner may go on.
    private func ownPage(of group: Group, _ service: any GroupPageService) async throws -> UUID? {
        guard let (status, place) = try await page(of: group, service) else { return nil }
        guard place == .here, status.isOwner else {
            throw SharedRoomError.failed("\(group.name)’s articles are still with its owner before you. Their phone has to open Totality first.")
        }
        return status.id
    }

    // MARK: The page

    func loadArticles(in shown: Group) async {
        let group = self.group(shown.room) ?? shown
        #if DEBUG
        // The made-up list the launch routes show has no server behind it.
        if groupPages == nil, articlePages[group.room]?.phase == .on { return }
        #endif
        guard let groupPages else {
            articlePages[group.room] = GroupArticles(phase: .failed(GroupPageError.unavailable.localizedDescription))
            return
        }
        do {
            guard let (status, place) = try await page(of: group, groupPages), status.articlesOn else {
                articlePages[group.room] = GroupArticles(phase: .off)
                return
            }
            let published = try await groupPages.articles(of: status.id)
            var publishers = Set<String>()
            if status.isOwner { publishers = Set(try await groupPages.publishers(of: status.id).map { $0.lowercased() }) }
            let waits = ownRole(in: group) == .owner && !(status.isOwner && place == .here)
            articlePages[group.room] = GroupArticles(
                phase: .on, status: status, publishers: publishers, published: published,
                waitsFor: waits ? follows[group.room]?.oldOwner ?? "" : nil)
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
            if let page = try await self.ownPage(of: group, service) {
                // It may be there only to list the group.
                if try await service.status(of: [page])[page]?.articlesOn == false {
                    try await (service as? any GroupListingService)?.turnOnArticles(page)
                }
                return
            }
            let key = GroupPageRef.newKey()
            let page = try await service.create(name: group.name, binding: GroupPageRef.binding(key: key, to: group.room))
            do {
                try await self.rooms.post(GroupPost.articles(GroupPageRef(page: page, key: key), heard: Self.joined(in: group).sorted()).encoded(), to: group.room)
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
            if let page = try await self.ownPage(of: group, service) {
                // A server from before public groups has no listings to ask about.
                if let listings = service as? any GroupListingService, (try? await listings.listing(of: page)) != nil {
                    try await listings.turnOffArticles(page)
                } else {
                    try await service.turnOff(page)
                }
                // A public group keeps its page, so the room keeps naming it.
                if try await service.status(of: [page])[page] != nil {
                    self.settledPages[group.room] = nil
                    return
                }
            }
            self.settledPages[group.room] = nil
            // The server having no such page is what counts. The room catches up when it can.
            try? await self.rooms.post(GroupPost.articles(nil).encoded(), to: group.room)
        }
    }

    @discardableResult
    func setMayPublish(_ member: GroupMember, _ may: Bool, in shown: Group) async -> Bool {
        let name = member.username.lowercased()
        return await changePage(of: shown) { group, service in
            guard let page = try await self.ownPage(of: group, service) else { return }
            // They may have stopped being an admin since the screen was drawn.
            guard !may || self.possiblePublishers(in: group).contains(where: { $0.username.lowercased() == name }) else {
                throw SharedRoomError.failed("Only an admin can publish as \(group.name).")
            }
            try await service.setPublisher(name, may, on: page)
        }
    }

    @discardableResult
    func takeDown(_ article: GroupPageArticle, in shown: Group) async -> Bool {
        guard let groupPages else { return false }
        notice = nil
        do {
            guard let (status, _) = try await page(of: group(shown.room) ?? shown, groupPages) else { throw GroupPageError.notAllowed }
            try await groupPages.takeDown(article.id, from: status.id)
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
        guard group.handover?.phase != .moving, group.handover?.phase != .finished else {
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
        var choices: [ArticleGroupChoice] = []
        for group in mine { choices.append(await choice(for: group, group.articlesPage.flatMap { status[$0] })) }
        return choices
    }

    private func choice(for group: Group, _ status: GroupPageStatus?) async -> ArticleGroupChoice {
        let isOwner = ownRole(in: group) == .owner
        let role = isOwner ? "Owner" : "Admin"
        let owner = group.owner.map { shownFirstName?($0) ?? "@\($0)" } ?? "The owner"
        var found = PagePlace.elsewhere
        if let status { found = await place(of: status, for: group) }
        if found == .unsettled {
            return ArticleGroupChoice(id: group.room, name: group.name, detail: Self.unsettled(group), group: nil)
        }
        guard let status, status.articlesOn, found != .elsewhere else {
            return ArticleGroupChoice(
                id: group.room, name: group.name,
                detail: isOwner ? "Articles are off. Turn them on in the group’s settings." : "Articles are off. \(owner) can turn them on.",
                group: nil)
        }
        guard status.mayPublish else {
            if isOwner {
                return ArticleGroupChoice(id: group.room, name: group.name, detail: "Articles are still with the owner before you.", group: nil)
            }
            return ArticleGroupChoice(id: group.room, name: group.name, detail: "\(owner) chooses who can publish.", group: nil)
        }
        // The name readers will see is the server's, which follows the group's.
        return ArticleGroupChoice(id: group.room, name: group.name, detail: role, group: ArticleGroup(page: status.id, name: status.name))
    }

    /// The group a doc is in, to start an article from it with that group chosen. Nil when you can't publish as it.
    public func articleGroup(ofDoc room: String) async -> ArticleGroup? {
        guard let group = groups.first(where: { $0.docs.contains { $0.room == room } }) else { return nil }
        return try? await articleGroups().first { $0.id == group.room }?.group
    }

    // MARK: Keeping the page in step

    /// Runs after each load, on the phone of whoever owns a page or is offered one. Each step says how things should be,
    /// so doing it again, or on two phones at once, changes nothing.
    func settlePages() async {
        guard !closed, phase == .ready, !settlingPages, let groupPages, let own = ownUsername?.lowercased() else { return }
        settlingPages = true
        defer { settlingPages = false }
        await settleListings()
        let due = groups.filter { group in
            guard group.articles != nil, group.owner?.lowercased() == own, group.handover?.phase != .finished,
                  !stale.contains(group.room), !group.listingIncomplete else { return false }
            guard let last = settledPages[group.room], last.seen == Self.pageLook(of: group) else { return true }
            return last.at.addingTimeInterval(Self.pageRest) < .now
        }
        guard !due.isEmpty, let status = try? await groupPages.status(of: due.compactMap(\.articlesPage)) else { return }
        for group in due {
            guard !closed, let page = group.articlesPage else { return }
            do {
                if let status = status[page], try await !settle(status, for: group, groupPages) { continue }
                settledPages[group.room] = (Self.pageLook(of: group), .now)
            } catch {
                // Tried again at the next load.
            }
        }
    }

    /// Everything about a group that its page depends on.
    private static func pageLook(of group: Group) -> Int {
        var hasher = Hasher()
        hasher.combine(group.articles)
        hasher.combine(group.name)
        hasher.combine(joined(in: group))
        hasher.combine(Set(group.members.filter { $0.role == .admin && !$0.isInvited }.map { $0.username.lowercased() }))
        hasher.combine(group.handover?.phase == .moving)
        return hasher.finalize()
    }

    /// Whether the page needs nothing more. It does while it's still with the owner before.
    private func settle(_ status: GroupPageStatus, for group: Group, _ service: any GroupPageService) async throws -> Bool {
        guard let ref = group.articles else { return true }
        if !status.isOwner {
            // Only for this very group, as the owner before it was handed over said.
            let here = ref.binding(to: group.room)
            guard status.isOfferedToMe, status.offeredBinding == here else {
                let found = await place(of: status, for: group)
                return found != .earlier && found != .unsettled
            }
            try await service.accept(status.id, binding: here)
        } else {
            let found = await place(of: status, for: group)
            if found != .here { return found != .unsettled }
        }
        if status.name != GroupPageName.clean(group.name) { try await service.rename(status.id, to: group.name) }
        let admins = Set(possiblePublishers(in: group).map { $0.username.lowercased() })
        for person in try await service.publishers(of: status.id) where !admins.contains(person.lowercased()) {
            try await service.setPublisher(person, false, on: status.id)
        }
        try await announce(ref, in: group)
        if articlePages[group.room] != nil { await loadArticles(in: group) }
        return true
    }

    /// Everyone in the group but its owner.
    private static func joined(in group: Group) -> Set<String> {
        Set(group.members.filter { !$0.isInvited }.map { $0.username.lowercased() }).subtracting([group.owner?.lowercased() ?? ""])
    }

    /// Tells the group's encrypted room about the page again when someone has joined since. They can't read what was
    /// posted before they were invited, and an invitation from an admin, or from an older app, doesn't tell them. It's
    /// the same page, so nothing else changes, and nothing is posted when everyone has heard.
    private func announce(_ ref: GroupPageRef, in group: Group) async throws {
        // While the group moves its new owner is copying this room.
        guard group.handover?.phase != .moving else { return }
        var heard = group.articlesHeard
        if let told = toldOfPage[group.room], told.ref == ref { heard.formUnion(told.people) }
        let new = Self.joined(in: group).subtracting(heard)
        guard !new.isEmpty else { return }
        try await rooms.post(GroupPost.articles(ref, heard: new.sorted()).encoded(), to: group.room)
        toldOfPage[group.room] = (ref, heard.union(new))
    }

    // MARK: Deleting the group

    /// Whether the server confirms that nothing is up any more. If it can't be asked, or doesn't say so, it isn't.
    func takeArticlesDown(before group: Group) async -> Bool {
        guard let ref = group.articles else { return true }
        guard let groupPages else {
            notice = "\(group.name)’s articles can’t be taken down from here. \(GroupPageError.unavailable.localizedDescription)"
            return false
        }
        let here = ref.binding(to: group.room)
        // What's up, in words. A page only for the listing has no articles.
        var what = listingOnlyPages.contains(ref.page.uuidString) ? "public listing" : "articles"
        do {
            var status = try await groupPages.status(of: [ref.page])[ref.page]
            if let offered = status, !offered.isOwner, offered.isOfferedToMe, offered.offeredBinding == here {
                // With as many pages as there can be, someone on the page's list can still take everything down.
                do { try await groupPages.accept(ref.page, binding: here) } catch GroupPageError.tooMany {}
                status = try await groupPages.status(of: [ref.page])[ref.page]
            }
            if let status { what = status.articlesOn ? "articles" : "public listing" }
            if let status {
                switch await place(of: status, for: group) {
                // Made for another group, so what's up there isn't this one's.
                case .elsewhere: return true
                case .unsettled:
                    notice = Self.unsettled(group)
                    return false
                case .here, .earlier: break
                }
                guard status.mayPublish else {
                    notice = "\(group.name)’s \(what) \(what == "articles" ? "are" : "is") still with its owner before you. Their phone has to open Totality first."
                    return false
                }
            }
            // What the phone can list may leave some out, so only the server's own word counts.
            if try await groupPages.close(ref.page, binding: status?.binding ?? here) { return true }
            notice = "\(group.name)’s \(what) couldn’t be taken down. Try deleting again."
        } catch {
            notice = "\(group.name)’s \(what) couldn’t be taken down. \(Self.describePage(error))"
        }
        return false
    }

    // MARK: Handing the group over

    /// Gives the page to the group's new owner, on the old owner's phone. Whoever is offered a page can take it at once,
    /// so this happens only when the old room itself says the handover is finished: until then it can be called off.
    /// Returns whether nothing is left to do.
    func movePage(_ follow: GroupFollow, to room: String) async -> Bool {
        guard let own = ownUsername?.lowercased(),
              let history = try? await rooms.historyForAccessCheck(of: follow.old), let old = readGroup(history, room: follow.old),
              old.owner?.lowercased() == own, let handover = old.handover, handover.phase == .finished,
              handover.moved[follow.old] == room, let heir = handover.heir, heir == follow.heir else { return false }
        // Turned off before it was finished.
        guard let ref = old.articles else { return true }
        guard let groupPages else { return false }
        let here = ref.binding(to: follow.old), next = ref.binding(to: room)
        do {
            guard var status = try await groupPages.status(of: [ref.page])[ref.page] else { return true }
            // Handed on twice before the first owner's phone got to it: taken over first, then given on.
            if !status.isOwner, status.isOfferedToMe, status.offeredBinding == here {
                try await groupPages.accept(ref.page, binding: here)
                guard let now = try await groupPages.status(of: [ref.page])[ref.page] else { return true }
                status = now
            }
            if status.isOwner {
                // One made for another group stays where it is.
                guard status.binding == here else { return true }
                if status.nextOwner?.lowercased() != heir || status.offeredBinding != next {
                    try await groupPages.offer(ref.page, to: heir, binding: next)
                }
                return true
            }
            // Taken already, perhaps handed on since.
            var later: String? = room
            for _ in 0...follows.count {
                guard let at = later else { break }
                if status.binding == ref.binding(to: at) { return true }
                later = follows.first { $0.value.old == at && $0.value.isDone }?.key
            }
            return false
        } catch {
            return false
        }
    }
}

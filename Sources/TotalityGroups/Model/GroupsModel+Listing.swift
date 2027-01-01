import Foundation
import TotalityCore

/// A group's public listing as this phone sees it, for someone it works for.
struct GroupPublicState: Equatable {
    var listing: GroupListing?
    /// Turned off here, and the server hasn't heard yet.
    var isWaitingToTurnOff = false
}

/// Public groups (GAP-11). The server holds only the listing. Who may change it is who may publish the group's
/// articles: the page's owner and the people on its list.
extension GroupsModel {
    var listingService: (any GroupListingService)? { groupPages as? any GroupListingService }

    private var listingStore: UserDefaults { defaults ?? .standard }
    private var listingKey: String { homeKey ?? "groups.home.\(ownUsername ?? "")" }

    /// Pages whose listing was turned off and isn't confirmed gone. Page IDs only.
    var unlisting: Set<String> {
        get { Set(listingStore.stringArray(forKey: listingKey + ".unlist") ?? []) }
        set { listingStore.set(newValue.sorted(), forKey: listingKey + ".unlist") }
    }

    /// The attached link of each page, made on this phone: its ID and when it expires. Zero once revoked. No link is kept.
    var attachedLinks: [String: [String]] {
        get { listingStore.dictionary(forKey: listingKey + ".linked") as? [String: [String]] ?? [:] }
        set { listingStore.set(newValue, forKey: listingKey + ".linked") }
    }

    /// The group's own invite links that still work, to choose from. This phone holds only the ones made on it.
    func publicLinkChoices(of group: Group, now: Date = .now) -> [StoredCreatedInviteLink] {
        (activeInviteLinks[group.room] ?? []).filter {
            $0.originalURL != nil && $0.hasEnded != true && $0.revokedAt == nil && $0.expiresAt > now
        }
    }

    @discardableResult
    func attachPublicLink(_ link: StoredCreatedInviteLink, of shown: Group) async -> Bool {
        guard let url = link.originalURL, await setPublicLink(url, of: shown) else { return false }
        if let page = (group(shown.room) ?? shown).articlesPage {
            attachedLinks[page.uuidString] = [link.id, String(link.expiresAt.timeIntervalSince1970)]
        }
        return true
    }

    /// The longest link, for the most people one can have,, made for the listing and attached.
    @discardableResult
    func makePublicLink(of shown: Group) async -> Bool {
        do {
            let link = try await createInviteLink(for: shown, ttl: GroupInviteTTL.allCases.max { $0.rawValue < $1.rawValue } ?? .day,
                                                  maxUses: GroupInviteMaxUses.allCases.max { $0.rawValue < $1.rawValue } ?? .one)
            return await attachPublicLink(link, of: shown)
        } catch {
            notice = Self.describe(error)
            return false
        }
    }

    /// The link stopped working, so it comes off the listing. Asked again at every load until the server has it.
    func linkRevoked(_ id: String, in group: Group) async {
        for (page, attached) in attachedLinks where attached.first == id { attachedLinks[page] = [id, "0"] }
        await settleLinks()
    }

    func settleLinks(now: Date = .now) async {
        guard let service = listingService else { return }
        for group in groups {
            guard !closed, let ref = group.articles, let attached = attachedLinks[ref.page.uuidString], attached.count == 2 else { continue }
            loadInviteLinks(for: group, now: now)
            let hasEnded = activeInviteLinks[group.room]?.contains { $0.id == attached[0] && $0.hasEnded == true } == true
            guard hasEnded || (Double(attached[1]) ?? 0) <= now.timeIntervalSince1970 else { continue }
            do {
                guard let page = try await listablePage(of: group, service) else { continue }
                try await service.setListing(page, binding: ref.binding(to: group.room), description: group.summary,
                                             memberCount: publicCount(of: group), picture: .keep, link: .set(nil), updateOnly: true)
                attachedLinks[ref.page.uuidString] = nil
            } catch {
                // Tried again at the next load.
            }
        }
    }

    /// Pages that are only for a listing, as last heard: they have no articles to speak of.
    var listingOnlyPages: Set<String> {
        get { Set(listingStore.stringArray(forKey: listingKey + ".bare") ?? []) }
        set { listingStore.set(newValue.sorted(), forKey: listingKey + ".bare") }
    }

    /// Rooms a deletion emptied and may have left, by group, so a retry after the app was closed can still finish.
    var emptiedForDeletion: [String: Set<String>] {
        get { (listingStore.dictionary(forKey: listingKey + ".emptied") as? [String: [String]] ?? [:]).mapValues { Set($0) } }
        set { listingStore.set(newValue.mapValues { $0.sorted() }, forKey: listingKey + ".emptied") }
    }

    /// Nil when this phone can't say how many, which is better than saying it wrong.
    func publicCount(of group: Group) -> Int? {
        guard !group.listingIncomplete, !group.hasUnreadable, !stale.contains(group.room) else { return nil }
        let count = group.members.filter { !$0.isInvited }.count
        return count > 0 ? count : nil
    }

    /// The group's page, when this account may change its listing. Nil when it may not or there's none.
    private func listablePage(of group: Group, _ service: any GroupListingService) async throws -> UUID? {
        guard let ref = group.articles, let status = try await service.status(of: [ref.page])[ref.page],
              status.mayPublish, await place(of: status, for: group) == .here else { return nil }
        if status.articlesOn { listingOnlyPages.remove(status.id.uuidString) } else { listingOnlyPages.insert(status.id.uuidString) }
        return status.id
    }

    /// Nil hides the switch: the server has no public groups, or it wouldn't work for this person.
    func publicState(of shown: Group) async -> GroupPublicState? {
        let group = self.group(shown.room) ?? shown
        guard let service = listingService else { return nil }
        let isOwner = ownRole(in: group) == .owner
        do {
            let page = try await listablePage(of: group, service)
            if page == nil {
                // An owner can make one, unless the group's page is still someone else's.
                guard isOwner else { return nil }
                if let ref = group.articles, try await service.status(of: [ref.page])[ref.page] != nil { return nil }
            }
            let listing = try await service.listing(of: page)
            let waits = page.map { unlisting.contains($0.uuidString) } ?? false
            return GroupPublicState(listing: listing, isWaitingToTurnOff: waits && listing != nil)
        } catch {
            // Off the network with a switch-off still owed: say so.
            if let page = group.articlesPage, unlisting.contains(page.uuidString) {
                return GroupPublicState(listing: GroupListing(), isWaitingToTurnOff: true)
            }
            return nil
        }
    }

    /// Lists the group. The room is told of a new page before anything is findable.
    @discardableResult
    func turnOnPublic(_ shown: Group) async -> Bool {
        await changeListing(of: shown) { group, service in
            var page = try await self.listablePage(of: group, service)
            var ref = group.articles
            if page == nil {
                guard self.ownRole(in: group) == .owner else { throw GroupPageError.notAllowed }
                let key = GroupPageRef.newKey()
                let made = try await service.listingPage(name: group.name, binding: GroupPageRef.binding(key: key, to: group.room))
                let new = GroupPageRef(page: made, key: key)
                do {
                    try await self.rooms.post(GroupPost.articles(new, heard: group.members.filter { !$0.isInvited }.map { $0.username.lowercased() }.sorted()).encoded(), to: group.room)
                } catch {
                    try? await service.turnOff(made)
                    throw error
                }
                page = made
                ref = new
                self.listingOnlyPages.insert(made.uuidString)
            }
            guard let page, let ref else { return }
            self.unlisting.remove(page.uuidString)
            try await service.setListing(page, binding: ref.binding(to: group.room), description: group.summary,
                                         memberCount: self.publicCount(of: group), picture: .keep, link: .keep, updateOnly: false)
        }
    }

    /// Remembered before the server is asked, and asked again at every load until it says the listing is gone.
    @discardableResult
    func turnOffPublic(_ shown: Group) async -> Bool {
        notice = nil
        let group = self.group(shown.room) ?? shown
        guard let service = listingService, let page = group.articlesPage else { return false }
        unlisting.insert(page.uuidString)
        do {
            try await service.removeListing(page)
            unlisting.remove(page.uuidString)
            // A page that was only for the listing is gone too. The room catches up when it can.
            if ownRole(in: group) == .owner, try await service.status(of: [page])[page] == nil {
                try? await rooms.post(GroupPost.articles(nil).encoded(), to: group.room)
                await load()
            }
            return true
        } catch {
            notice = Self.describePage(error)
            return !unlisting.contains(page.uuidString)
        }
    }

    @discardableResult
    func setPublicPicture(_ data: Data?, of shown: Group) async -> Bool {
        var small: Data?
        if let data {
            guard let made = PublicPicture.stripped(data) else {
                notice = "That picture can’t be used."
                return false
            }
            small = made
        }
        return await changeListed(shown, picture: .set(small))
    }

    /// Only a whole Totality invite link can be attached.
    @discardableResult
    func setPublicLink(_ text: String?, of shown: Group) async -> Bool {
        var link: String?
        if let text {
            guard let parsed = InviteLink.parse(text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                notice = "That isn’t a Totality invite link."
                return false
            }
            link = parsed.urlString
        }
        let isDone = await changeListed(shown, link: .set(link))
        // Another link, or none, is what's listed now.
        if isDone, let page = (group(shown.room) ?? shown).articlesPage { attachedLinks[page.uuidString] = nil }
        return isDone
    }

    private func changeListed(_ shown: Group, picture: ListingChange<Data> = .keep, link: ListingChange<String> = .keep) async -> Bool {
        await changeListing(of: shown) { group, service in
            guard let ref = group.articles, let page = try await self.listablePage(of: group, service),
                  !self.unlisting.contains(page.uuidString) else { throw GroupPageError.notAllowed }
            try await service.setListing(page, binding: ref.binding(to: group.room), description: group.summary,
                                         memberCount: self.publicCount(of: group), picture: picture, link: link, updateOnly: true)
        }
    }

    private func changeListing(of shown: Group, _ change: @MainActor (Group, any GroupListingService) async throws -> Void) async -> Bool {
        guard let service = listingService, !isWorking else { return false }
        notice = nil
        guard let group = await current(shown) else { return false }
        guard ownRole(in: group)?.manages == true else {
            notice = "Only the owner and admins can change this."
            return false
        }
        isWorking = true
        var isDone = true
        do {
            try await change(group, service)
        } catch {
            notice = Self.describePage(error)
            isDone = false
        }
        isWorking = false
        // The room may have been told of a page.
        await load()
        return isDone
    }

    /// Runs after each load: finishes switch-offs, then brings listings' description and count up to date.
    func settleListings() async {
        guard let service = listingService else { return }
        for id in unlisting {
            guard let page = UUID(uuidString: id) else { continue }
            do {
                try await service.removeListing(page)
                unlisting.remove(id)
            } catch GroupPageError.notAllowed {
                // Someone else's to run now. They see it's still on.
                unlisting.remove(id)
            } catch {
                // Tried again at the next load.
            }
        }
        await settleLinks()
        var synced = listingStore.dictionary(forKey: listingKey + ".listed") as? [String: [String]] ?? [:]
        for group in groups {
            guard !closed, let ref = group.articles, ownRole(in: group)?.manages == true, !stale.contains(group.room),
                  !group.listingIncomplete, group.handover?.phase != .moving, !unlisting.contains(ref.page.uuidString) else { continue }
            let count = publicCount(of: group)
            let look = "\(count ?? 0)\n\(group.summary)", id = ref.page.uuidString
            if let last = synced[id], last.count == 2, last[0] == look,
               let at = Double(last[1]), Date.now.timeIntervalSince1970 - at < 600 { continue }
            do {
                if let page = try await listablePage(of: group, service), try await service.listing(of: page) != nil {
                    try await service.setListing(page, binding: ref.binding(to: group.room), description: group.summary,
                                                 memberCount: count, picture: .keep, link: .keep, updateOnly: true)
                }
                synced[id] = [look, String(Date.now.timeIntervalSince1970)]
            } catch {
                // Tried again at the next load.
            }
        }
        listingStore.set(synced, forKey: listingKey + ".listed")
    }
}

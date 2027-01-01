#if DEBUG
import SwiftUI
import TotalityCore
import TotalityUI

/// Disposable `#if DEBUG` previews of the real Group create, join-by-link, and handover sheets.
/// Never reads or writes the signed-in account's rooms or network.
@MainActor
public enum DebugGroupsPreview {
    static func makeModel(inviting: Bool = false) -> GroupsModel {
        let model = GroupsModel(rooms: PreviewGroupRooms(), defaults: UserDefaults(suiteName: "debug.groups.\(UUID().uuidString)"))
        model.phase = .ready
        model.signSample(as: "mckay")
        model.groups = [sampleGroup]
        model.inviteTimestamps[sampleGroup.room] = ["river_guide": Date.now.addingTimeInterval(-2 * 86_400)]
        if inviting {
            let candidates = sampleGroup.members.filter { ["leo", "ana"].contains($0.username) }
            model.groups[0].members.removeAll { candidates.contains($0) }
            model.groups.append(Group(room: "!friends:preview.invalid", name: "Friends", template: .club,
                                      showStatus: false, channels: [], members: candidates))
            model.activeInviteLinks[sampleGroup.room] = [
                StoredCreatedInviteLink(id: "sample", groupRoomId: sampleGroup.room, role: "member", maxUses: 10,
                                        usesCount: 3, authorityGeneration: 1, expiresAt: .now.addingTimeInterval(7 * 86_400),
                                        createdAt: .now, originalURL: "https://preview.invalid/invite")
            ]
        }
        return model
    }

    private static let tripLead: GroupCustomRole = {
        var role = GroupCustomRole(name: "Trip lead", startingFrom: .member, docDefault: .edit)
        role.people = .invite
        role.addsChannels = true
        role.channelExceptions = ["!leads:preview.invalid": .read]
        return role
    }()

    private static let sampleGroup: Group = {
        var group = Group(
        room: "!trail-crew:preview.invalid",
        name: "Trail Crew",
        template: .club,
        showStatus: false,
        channels: ["general", "gear", "leads"].enumerated().map {
            GroupChannel(room: "!\($0.element):preview.invalid", name: $0.element, order: $0.offset)
        },
        members: [
            GroupMember(username: "mckay", role: .owner),
            GroupMember(username: "priya", role: .admin),
            GroupMember(username: "sam", role: .member, customRole: tripLead),
            GroupMember(username: "leo", role: .member),
            GroupMember(username: "ana", role: .guest),
            GroupMember(username: "river_guide", role: .member, isInvited: true),
        ]
    )
        group.roles = GroupRoles(sample: [tripLead])
        return group
    }()

    public static func documentModel(page: String, state: String, host: any GroupDocHosting) -> GroupsModel {
        let model = GroupsModel(rooms: PreviewGroupRooms())
        model.docHosts[.reader] = host
        model.applyDebugDocs(state: state, page: page)
        if page == "access", !model.groups.isEmpty {
            model.groups[0].members = sampleGroup.members.filter { !$0.isInvited }
        }
        return model
    }

    @ViewBuilder public static func documentView(model: GroupsModel) -> some View {
        if let group = model.group(GroupsModel.debugTrailCrew) {
            GroupDocsView(model: model, group: group, path: .constant([]), chosen: .constant(nil), wikiPage: .constant(nil),
                          directDocument: true)
                .environment(\.peopleFaces, TrailFaces.shared)
                .environment(\.personCard, nil)
        }
    }

    public static func detents(for page: String) -> Set<PresentationDetent> {
        switch page {
        case "newgroup", "invite": GroupSheet.create.detents(expanded: false)
        case "joinlink": GroupSheet.join.detents(expanded: false)
        case "newlink", "gmute": [.fraction(0.65), .large]
        case "gleave", "gdelete", "gexport": [.medium, .large]
        default: [.large]
        }
    }

    /// The pages over Trail Crew, for `-show groups -at <page>`. Nil for any other name.
    public static let samplePages: Set<String> = ["members", "invite", "newlink", "roles", "creating", "joining", "role", "role-pick", "viewas", "m-roles",
                                                   "group", "m-group", "m-channel", "gmute", "gsearch", "removed", "gpublic",
                                                   "gsettings", "gleave", "gdelete", "gexport", "garticles", "gforum", "topic", "m-topic",
                                                   "gcal", "gevent", "gask", "gfind", "gavail"]

    public static let fullPages: Set<String> = ["group", "m-group", "m-channel", "gforum", "gsettings", "garticles", "removed", "gcal", "gevent", "gask"]

    @ViewBuilder public static func samplePage(_ page: String, onDone: @escaping () -> Void) -> some View {
        pageContent(page, onDone: onDone)
            .environment(\.peopleFaces, TrailFaces.shared)
            .environment(\.personCard, nil)
    }

    @ViewBuilder private static func pageContent(_ page: String, onDone: @escaping () -> Void) -> some View {
        let model = makeModel(inviting: page == "invite")
        switch page {
        // A held menu can't be opened by a launch option, so the menu routes show the page it's on.
        case "group", "m-group", "m-channel", "gforum": groupPage(forum: page == "gforum")
        case "gpublic": PublicGroupPage(directory: SampleDirectory(), card: publicCard, join: { _ in }, onClose: onDone)
        case "gmute": GroupNotificationsSheet(model: talking(), group: talkingGroup, onClose: onDone)
        case "gsearch": GroupSearchView(model: talking(), group: talkingGroup, openWiki: { _ in }, openDocument: { _ in })
        case "gsettings": NavigationStack { GroupSettingsView(model: talking(), group: talkingGroup) { _ in } }
        case "gleave": OwnerLeaveSheet(name: talkingGroup.name, canHandOver: true, onHandOver: onDone, onClose: onDone)
        case "gdelete": GroupDeleteConfirm(model: talking(), group: talkingGroup, onDelete: onDone, onClose: onDone)
        case "gexport": GroupExportView(model: talking(), group: talkingGroup, onDone: onDone)
        case "garticles": NavigationStack { GroupArticlesView(model: articles(), group: talkingGroup) }
        case "removed": GroupRemovedView(model: removedModel(), room: sampleGroup.room, onClose: onDone)
            .padding(Space.s4).frame(maxHeight: .infinity, alignment: .top).background(Backdrop().ignoresSafeArea())
        case "topic", "m-topic": topicPage()
        case "gcal": calendarPage()
        case "gask": askPage()
        case "gfind": AgentJobSheet(model: agentsModel(), group: talkingGroup, id: sampleJob, onEdit: { _ in }, onClose: onDone)
        case "gavail": GroupAvailabilityView(model: agentsModel(), group: talkingGroup, onDone: onDone)
        case "gevent": eventPage()
        case "newgroup": newGroupView(onDone: onDone)
        case "joinlink": joinGroupView(onDone: onDone)
        case "members": NavigationStack { GroupMembersView(model: model, group: sampleGroup) }
        case "invite": GroupInviteSheet(model: model, group: sampleGroup, onDone: onDone)
        case "newlink": NewInviteLinkSheet(model: model, group: sampleGroup, onDone: onDone)
        case "creating": NewGroupView(model: creating(model), name: "Trail Crew") { _ in onDone() }
        case "joining": GroupJoiningView(name: "Wasatch Book Club", onBack: onDone) {}.padding(Space.s4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).background(Backdrop().ignoresSafeArea())
        case "role", "m-roles":
            NavigationStack { RoleEditorView(model: model, group: sampleGroup, role: tripLead, isNew: false) {} }
        case "viewas": NavigationStack { RoleViewAsView(group: sampleGroup, role: tripLead, name: tripLead.name) }
        case "role-pick":
            RolePickSheet(choices: [(.base(.admin), "Admin"), (.custom(tripLead.id), tripLead.name),
                                    (.base(.member), "Member"), (.base(.guest), "Guest")],
                          current: .base(.admin), roles: sampleGroup.roles, onPick: { _ in }, onClose: onDone)
        default: NavigationStack { GroupRolesView(model: model, group: sampleGroup) }
        }
    }

    /// Trail Crew with talk in it: previews, a waiting channel and three forum topics. Memory only.
    private static let talkingGroup: Group = {
        var group = Group(room: sampleGroup.room, name: "Trail Crew", template: .club, showStatus: false,
                          channels: ["general", "gear", "random"].enumerated().map {
                              GroupChannel(room: "!\($0.element):preview.invalid", name: $0.element, order: $0.offset)
                          } + [GroupChannel(room: "!forum:preview.invalid", name: "forum", order: 3, kind: .forum),
                               GroupChannel(room: "!calendar:preview.invalid", name: "calendar", order: 4, kind: .calendar)],
                          members: sampleGroup.members)
        group.roles = sampleGroup.roles
        return group
    }()

    private static func talking() -> GroupsModel {
        let model = makeModel()
        model.groups = [talkingGroup]
        for channel in talkingGroup.channels { model.verified.insert(GroupsModel.pair(talkingGroup.room, channel)) }
        model.unread["!general:preview.invalid"] = 2
        let lines = ["!general:preview.invalid": "Dana: Trailhead at 7, bring layers",
                     "!gear:preview.invalid": "Sam: I have the spare stove", "!random:preview.invalid": "Priya: Photos are up"]
        model.channelPreview = { lines[$0] }
        return model
    }

    private static func articles() -> GroupsModel {
        let model = talking()
        model.articlePages[talkingGroup.room] = GroupArticles(phase: .on, published: [
            GroupPageArticle(id: UUID(), title: "Winter on the Wasatch front", handle: "priya",
                             publishedAt: .now.addingTimeInterval(-19 * 86_400)),
            GroupPageArticle(id: UUID(), title: "What we carry", handle: "dana",
                             publishedAt: .now.addingTimeInterval(-31 * 86_400)),
        ])
        return model
    }

    private static func groupPage(forum: Bool) -> some View {
        let model = talking()
        var group = talkingGroup
        if pageState == "empty", !forum {
            group.members = group.members.filter { $0.username == "mckay" }
            model.groups = [group]
        }
        if forum { model.showingForum = group.room }
        // Scrolls as Home does, so large text is never squeezed.
        return NavigationStack {
            ScrollView { GroupView(model: model, group: group).padding(Space.s4) }
                .background(Backdrop().ignoresSafeArea())
        }
    }

    /// Two made-up listings, and nothing that reaches the server.
    private struct SampleDirectory: PublicGroupDirectory {
        func searchPublicGroups(_ query: String) async throws -> [PublicGroupCard] { [] }
        func blockPublicGroup(_ id: UUID) async throws {}
        func blockedPublicGroups() async throws -> [BlockedPublicGroup] { [] }
        func unblockPublicGroup(_ id: UUID) async throws {}
        func reportPublicGroup(_ id: UUID, reason: String) async throws {}
    }

    private static let publicCard = PublicGroupCard(
        id: sampleJob, name: "Wasatch Hikers", description: "Weekend hikes along the Wasatch front.", picture: nil,
        memberCount: 128, inviteLink: URL(string: InviteLink.generate().urlString))

    static let sampleJob = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!

    /// Trail Crew with one search everyone has answered and everyone's status. Memory only; nothing is read or sent.
    static func agentsModel(now: Date = .now) -> GroupsModel {
        let model = talking()
        let room = talkingGroup.room
        model.holdsSampleBoards = true
        model.askOn = [room]
        if pageState == "loading" { return model }
        if pageState == "failed" { model.calendarFailures.insert(room); return model }
        var board = AgentBoard()
        board.enabled = true
        if pageState != "empty" {
            let calendar = Calendar.current
            let day = calendar.startOfDay(for: now.addingTimeInterval(2 * 86_400))
            func at(_ offset: Int, _ hour: Int) -> Date { day.addingTimeInterval(TimeInterval(offset * 86_400 + hour * 3600)) }
            let people = talkingGroup.members.filter { !$0.isInvited && $0.username != "mckay" }.map(\.username)
            var job = AgentJob(id: sampleJob, author: "mckay", created: now, title: "Gear swap", start: at(0, 18), end: at(3, 12),
                               minutes: 60, to: people)
            for (index, name) in people.enumerated() {
                job.replies[name] = index == 0 ? [DateInterval(start: at(0, 18), end: at(3, 12))]
                    : [DateInterval(start: at(0, 19), end: at(1, 6)), DateInterval(start: at(1, 9 + index), end: at(3, 8))]
            }
            board.jobs[job.id] = job
            for (index, name) in (["mckay"] + people).prefix(4).enumerated() {
                let until = now.addingTimeInterval(TimeInterval(2 + index * 3) * 3600)
                board.statuses[name] = index.isMultiple(of: 2) ? .free(until: until) : .busy(until: until)
            }
        }
        model.agentBoards[room] = board
        if pageState != "empty" {
            model.agentGrants = [AgentGrant(group: room, groupName: talkingGroup.name, since: now)]
            model.availabilitySharing[room] = AvailabilitySharing(focus: false)
        }
        return model
    }

    private static func askPage() -> some View {
        let model = agentsModel()
        model.debugOpensAsk = talkingGroup.room
        return NavigationStack {
            ScrollView { GroupView(model: model, group: talkingGroup).padding(Space.s4) }
                .background(Backdrop().ignoresSafeArea())
        }
    }

    /// What `-as` asked for, which the calendar pages draw.
    public static var pageState = "sample"
    static let sampleEvent = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!

    /// Trail Crew with two made-up events in the days ahead. Memory only.
    static func calendarModel(state: String, now: Date = .now) -> GroupsModel {
        let model = talking()
        let room = talkingGroup.room
        let calendar = Calendar.current
        func event(_ id: UUID, _ title: String, on number: Int, hour: Int, minute: Int, place: String, going: Int, maybe: Int) -> GroupCalendar.Item {
            // In the month on screen, on the mockup's own days.
            var parts = calendar.dateComponents([.year, .month], from: now)
            parts.day = number
            let day = calendar.date(from: parts) ?? now
            let start = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
            let link = ContentRef(module: .messages, kind: .post, id: UUID(),
                                  keyRef: .room(roomID: "!general:preview.invalid", eventID: "$channel"),
                                  preview: .init(title: "#general"))
            var item = GroupCalendar.Item(id: id, author: "dana", created: now, post: CalendarPost(
                kind: .event, id: id, title: title, start: start, end: start.addingTimeInterval(7200), allDay: false,
                place: place, link: (try? JSONEncoder().encode(link)).map { String(decoding: $0, as: UTF8.self) },
                remindMinutes: 60, askAnswers: true))
            item.answers = ["mckay": .going]
            for number in 1..<going { item.answers["going\(number)"] = .going }
            for number in 0..<maybe { item.answers["maybe\(number)"] = .maybe }
            return item
        }
        let events = [event(sampleEvent, "Dawn hike", on: 26, hour: 6, minute: 30, place: "Lake Blanche trailhead", going: 5, maybe: 1),
                      event(UUID(uuidString: "01000000-0000-0000-0000-000000000003") ?? UUID(), "Gear swap", on: 30, hour: 18, minute: 0, place: "Sam’s garage", going: 3, maybe: 0)]
        model.visibleLayers = [room]
        switch state {
        case "loading": model.phase = .loading
        case "failed": model.calendarFailures.insert(room)
        case "empty": model.calendars[room] = GroupCalendar()
        default: model.calendars[room] = GroupCalendar(saved: events, reported: [:])
        }
        return model
    }

    private static func calendarPage() -> some View {
        let model = calendarModel(state: pageState)
        // Names no event, so it only brings up the tab.
        model.requestedCalendarEvent = (group: talkingGroup.room, event: "")
        return NavigationStack {
            ScrollView { GroupView(model: model, group: talkingGroup).padding(Space.s4) }
                .background(Backdrop().ignoresSafeArea())
        }
    }

    private static func eventPage() -> some View {
        let model = calendarModel(state: pageState)
        model.placeForecaster = { PreviewForecasts() }
        return GroupEventDetail(model: model, group: talkingGroup, id: sampleEvent)
    }

    private static let sampleTopic = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    static func forumHistory() -> SharedRoomHistory {
        let tent = sampleTopic, answer = UUID(), driving = UUID(), course = UUID()
        let posts: [(String, ForumPost)] = [
            ("priya", ForumPost(kind: .topic, id: course, title: "Avalanche course dates", tags: [], body: "")),
            ("priya", ForumPost(kind: .lock, topic: course, locked: true)),
            ("leo", ForumPost(kind: .topic, id: driving, title: "Who’s driving Friday?", tags: ["Trips"], body: "")),
            ("priya", ForumPost(kind: .topic, id: tent, title: "Best tent for wind?", tags: ["Gear"], body: "")),
            ("sam", ForumPost(kind: .reply, id: answer, topic: tent, body: "Anything with a low ridge and eight stakes. Mine held at 50 mph on Naomi.")),
            ("leo", ForumPost(kind: .reply, id: UUID(), topic: tent, body: "Bring extra cord whatever you pick.")),
            ("dana", ForumPost(kind: .reply, id: UUID(), topic: tent, body: "We have two in shared gear.")),
            ("priya", ForumPost(kind: .answer, topic: tent, reply: answer)),
        ]
        let events = posts.enumerated().compactMap { index, post -> SharedRoomEvent? in
            guard let body = try? post.1.encoded() else { return nil }
            return .post(id: "forum\(index)", sender: post.0, date: .now.addingTimeInterval(Double(index - 100) * 60), body: body)
        }
        let levels = Dictionary(uniqueKeysWithValues: talkingGroup.members.map { ($0.username, $0.role.rawValue) })
        return SharedRoomHistory(events: [.roles(levels)] + events, members: talkingGroup.members.map { SharedRoomMember(username: $0.username, level: $0.role.rawValue) },
                                 isEncrypted: true)
    }

    private static func topicPage() -> some View {
        ForumTopicView(model: talking(), group: talkingGroup,
                       forum: .constant(Forum.reading(history: forumHistory(), group: talkingGroup)), id: sampleTopic)
    }

    private static func removedModel() -> GroupsModel {
        let model = makeModel()
        model.showSampleRemoval(room: sampleGroup.room, name: "Trail Crew", by: "@dana:preview.invalid")
        return model
    }

    private static func creating(_ model: GroupsModel) -> GroupsModel {
        model.showSampleCreation("Trail Crew")
        return model
    }

    public static func newGroupView(onDone: @escaping () -> Void) -> some View {
        NewGroupView(model: makeModel(), name: "Trail Crew") { _ in onDone() }
    }

    public static func joinGroupView(onDone: @escaping () -> Void) -> some View {
        JoinGroupLinkSheet(model: makeModel(), onDone: onDone)
    }

    public static func handoverView(onDone: @escaping () -> Void) -> some View {
        let model = makeModel()
        model.groups[0].members.removeAll { $0.username == "leo" }
        return NewOwnerView(model: model, group: sampleGroup, onInvite: onDone, onDone: onDone)
            .environment(\.peopleFaces, TrailFaces.shared)
    }
}

@MainActor
final class TrailFaces: PeopleFaces {
    static let shared = TrailFaces()
    func want(_ username: String) {}
    func photo(of username: String) -> Data? { nil }
    func shownName(of username: String) -> String {
        switch username.lowercased() {
        case "mckay", "dana": "Dana Whitfield"
        case "priya": "Priya Nair"
        case "sam": "Sam Okafor"
        case "leo": "Leo Marsh"
        case "ana": "Ana Reyes"
        default: "@"+username
        }
    }
}

@MainActor
private final class PreviewGroupRooms: GroupRooms {
    var unavailableReason: String?
    var ownUsername: String? { get async { "mckay" } }
    var deviceID: String? { get async { "PREVIEW" } }

    func groups() async throws -> [String] { [] }
    func invites() async throws -> [SharedRoomInvite] { [] }
    func invitedRole(for invite: SharedRoomInvite) async -> GroupRole? { nil }
    func allocate(_ kind: GroupRoomKind, inviting people: [String: Int]) async throws -> GroupRoomAllocation { throw SharedRoomError.unavailable("Preview only") }
    func allocate(_ kind: GroupRoomKind, following old: String, handover: UUID, levels: [String: Int], redact: Int?) async throws -> GroupRoomAllocation { throw SharedRoomError.unavailable("Preview only") }
    func successor(_ room: String) async -> GroupSuccessor? { nil }
    func allowMove(by heir: String, handover: UUID, until: Date, in room: String) async throws {}
    func endMove(in room: String) async throws {}
    func predecessor(of room: String) async throws -> String? { nil }
    func successors(of old: Set<String>) async throws -> [String: [String]] { [:] }
    func bringAlong(_ username: String, to room: String) async throws -> GroupBringAlong { .refused }
    func invite(_ username: String, level: Int, to room: String) async throws {}
    func setLevel(_ level: Int, for username: String, in room: String) async throws {}
    func power(of room: String) async throws -> GroupRoomPower {
        GroupRoomPower(members: [], rules: RoomPowerSettings(eventsDefault: 0))
    }
    func change(_ change: RoomLevelChange, in room: String) async throws {}
    func inviteOnly(_ username: String, to room: String) async throws {}
    func remove(_ username: String, from room: String) async throws {}
    func accept(_ room: String) async throws {}
    func leave(_ room: String) async throws {}
    func lockChannel(_ room: String) async throws {}
    func forget(_ room: String) async throws {}
    func channelOccupants(_ room: String) async throws -> Set<String> { [] }
    func membership(in room: String) -> GroupMembership? { .joined }
    func membershipChange(in room: String) async -> GroupMembershipChange? { nil }
    func channelInvites() async throws -> [SharedRoomInvite] { [] }
    func docInvites() async throws -> [SharedRoomInvite] { [] }
    func inviter(of room: String) async -> String? { nil }
    func isChannelRoom(_ room: String) async -> Bool? { false }
    func isDocRoom(_ room: String) async -> Bool? { false }
    func members(of room: String) async throws -> [SharedRoomMember] { [] }
    func freshMembers(of room: String) async throws -> [SharedRoomMember] {
        room == "!trail-crew:preview.invalid" ? [SharedRoomMember(username: "mckay", role: .owner)] : []
    }
    func history(of room: String) async throws -> SharedRoomHistory {
        room == "!forum:preview.invalid" ? DebugGroupsPreview.forumHistory()
            : SharedRoomHistory(events: [], members: [], isEncrypted: true)
    }
    func historyForAccessCheck(of room: String) async throws -> SharedRoomHistory {
        SharedRoomHistory(events: [], members: [], isEncrypted: true)
    }
    func publicationHistory(of room: String) async throws -> SharedRoomHistory {
        SharedRoomHistory(events: [], members: [], isEncrypted: true)
    }
    func post(_ body: String, to room: String) async throws {}
    func post(_ body: String, msgtype: String, to room: String) async throws {}
    func rotateSession(in room: String) async throws {}
    func redact(_ event: String, in room: String) async throws {}
    func unreadCounts(_ rooms: [String]) async -> [String: Int] { [:] }
    func lastMembershipEvent(of username: String, in room: String) async throws -> String? { nil }
    func isGroupInvite(for invite: SharedRoomInvite) async -> Bool { false }
}

/// Invented weather for the sample event.
private struct PreviewForecasts: PlaceForecastProvider {
    let module = ModuleID.weather
    let kinds: Set<ContentKind> = []

    func forecast(on date: Date, in display: Calendar) async -> DayForecast? { nil }

    func cachedHour(for location: PlaceForecastLocation, at date: Date) async -> HourForecast? {
        HourForecast(temperature: 28, conditions: "Clear", systemImage: "cloud.sun")
    }

    func cachedPlaceForecast(for location: PlaceForecastLocation, on date: Date, in display: Calendar) async -> PlaceForecastState {
        let day = DayForecast(day: date, place: "Lake Blanche", high: 31, low: 18, unit: "°F", conditions: "Snow", systemImage: "cloud.snow", chance: 80)
        return .ready(PlaceForecast(day: day, temperature: 28, currentConditions: "Clear", updatedAt: date, isCached: true))
    }

    func checkPlaceForecast(for location: PlaceForecastLocation, on date: Date, in display: Calendar) async -> PlaceForecastState {
        await cachedPlaceForecast(for: location, on: date, in: display)
    }
}
#endif

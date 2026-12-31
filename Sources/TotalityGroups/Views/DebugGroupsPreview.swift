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
        case "newlink": [.fraction(0.65), .large]
        default: [.large]
        }
    }

    /// The pages over Trail Crew, for `-show groups -at <page>`. Nil for any other name.
    public static let samplePages: Set<String> = ["members", "invite", "newlink", "roles", "creating", "joining", "role", "role-pick", "viewas", "m-roles"]

    @ViewBuilder public static func samplePage(_ page: String, onDone: @escaping () -> Void) -> some View {
        pageContent(page, onDone: onDone)
            .environment(\.peopleFaces, TrailFaces.shared)
            .environment(\.personCard, nil)
    }

    @ViewBuilder private static func pageContent(_ page: String, onDone: @escaping () -> Void) -> some View {
        let model = makeModel(inviting: page == "invite")
        switch page {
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
        SharedRoomHistory(events: [], members: [], isEncrypted: true)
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
#endif

import SwiftUI
import TotalityCore
import TotalityUI

/// The public groups blocked from search, to undo it. Listed beside blocked people.
struct BlockedGroupsSheet: View {
    let directory: any PublicGroupDirectory
    let onClose: () -> Void
    @State private var groups: [BlockedPublicGroup]?
    @State private var problem: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s2) {
                HStack {
                    Text("Blocked groups").font(Typeface.body)
                    Spacer(minLength: Space.s2)
                    HeaderPill("Done", action: onClose)
                }
                if let problem {
                    Text(problem).font(Typeface.body)
                    HeaderPill("Try again") { Task { await load() } }
                } else if let groups {
                    if groups.isEmpty { Text("No blocked groups").font(Typeface.body) }
                    ForEach(groups) { group in
                        HStack {
                            Text(group.name).font(Typeface.body)
                            Spacer(minLength: Space.s2)
                            HeaderPill("Unblock") { Task { await unblock(group) } }
                        }
                    }
                } else {
                    ProgressView()
                }
            }
            .padding(Space.s4)
        }
        .background(Backdrop().ignoresSafeArea())
        .task { await load() }
    }

    private func load() async {
        problem = nil
        do { groups = try await directory.blockedPublicGroups() } catch { problem = error.localizedDescription }
    }

    private func unblock(_ group: BlockedPublicGroup) async {
        do {
            try await directory.unblockPublicGroup(group.id)
            await load()
        } catch {
            problem = error.localizedDescription
        }
    }
}

#if DEBUG
/// Two made-up blocked groups for `-show social -at soc-blockedgroups`. Nothing reaches the server.
struct SampleBlockedGroups: PublicGroupDirectory {
    func searchPublicGroups(_ query: String) async throws -> [PublicGroupCard] { [] }
    func blockPublicGroup(_ id: UUID) async throws {}
    func blockedPublicGroups() async throws -> [BlockedPublicGroup] {
        [BlockedPublicGroup(id: UUID(), name: "Crypto Signals"), BlockedPublicGroup(id: UUID(), name: "Night Sellers")]
    }
    func unblockPublicGroup(_ id: UUID) async throws {}
    func reportPublicGroup(_ id: UUID, reason: String) async throws {}
}
#endif

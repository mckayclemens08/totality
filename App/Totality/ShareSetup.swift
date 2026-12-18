import Foundation
import TotalityCore
import TotalityGroups

/// The app's side of the Safari share sheet: the channels it may list, and the pages it saved for Reader.
@MainActor
enum ShareSetup {
    /// Text channels in every group, for the share sheet. Sealed in the App Group for this account only.
    static func writeDirectory(_ groups: [Group]) {
        guard let handoff = ShareHandoff.shared, let account = SharedContainer.signedInAccount else { return }
        let channels = groups.flatMap { group in
            group.channels.filter { $0.kind == .text }.map {
                ShareChannel(room: $0.room, group: group.name, name: $0.name, members: group.members.filter { !$0.isInvited }.count)
            }
        }
        let directory = ShareDirectory(account: account, channels: channels)
        guard handoff.directory(account: account) != directory else { return }
        try? handoff.writeDirectory(directory)
    }

    private static var taking = false

    /// Puts pages saved from Safari into Reader as notes, then forgets them. One pass at a time, so a page
    /// is never added twice. A page Reader won't take stays for next time without holding up the rest.
    /// Returns how many went in.
    static func takeLinks(into reader: (any ContentReceiver)?) async -> Int {
        guard !taking, let reader, let handoff = ShareHandoff.shared, let account = SharedContainer.signedInAccount else { return 0 }
        taking = true
        defer { taking = false }
        handoff.pruneUnreadable()
        var taken = 0
        for link in handoff.pendingLinks(account: account) {
            guard SharedContainer.signedInAccount == account else { break }
            do {
                _ = try await reader.receive(noteTitled: link.title, body: link.noteBody)
                handoff.remove(link.id)
                taken += 1
            } catch {
                continue
            }
        }
        return taken
    }
}

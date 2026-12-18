import Foundation
import Observation
import TotalityCore

/// What Safari handed the share sheet.
public struct SharedPage: Equatable, Sendable {
    public var url: URL?
    public var title: String
    public var selection: String?

    public init(url: URL?, title: String, selection: String?) {
        self.url = url
        self.title = title
        self.selection = selection
    }

    public var host: String { url?.host(percentEncoded: false).map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? "" }
    public var hasSomething: Bool { url != nil || !(selection ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

public enum SharePostingError: Error, Equatable {
    /// This iPhone's copy of the channel is behind the server: who's in it, or who may post.
    case outOfDate
    /// You can no longer post in the room.
    case noAccess
}

/// Posting from the share sheet. The extension does it with the app's encrypted Matrix session.
public protocol SharePosting: Sendable {
    /// Whether this account can still post in the room.
    func canPost(in room: String) async throws -> Bool
    /// Sends the note, if any, and the link as one end-to-end encrypted message.
    func post(note: String, link: URL, in room: String) async throws
}

/// The Safari share sheet (app-wide mockup, screens 1–3): choose a channel, approve the post, or save
/// the page privately to Reader. Nothing is posted before Post is tapped.
@MainActor
@Observable
public final class SafariShareModel {
    public enum Step: Equatable {
        case noLink
        case channels
        case approve(ShareChannel)
        case accessLost(ShareChannel)
        case finished(String)
    }

    public enum Checking: Equatable { case idle, checking, failed, outOfDate }

    public private(set) var step: Step
    public private(set) var checking = Checking.idle
    public private(set) var posting = false
    public private(set) var problem: String?
    public var query = ""
    public var note = ""
    public var chosen: ShareChannel?
    public let page: SharedPage
    public let channels: [ShareChannel]
    /// Signed out, or Messages not yet set up on this iPhone.
    public let isSignedIn: Bool

    @ObservationIgnored private let account: String?
    @ObservationIgnored private let handoff: ShareHandoff?
    @ObservationIgnored private let poster: (any SharePosting)?

    public init(page: SharedPage, account: String?, handoff: ShareHandoff?, poster: (any SharePosting)?) {
        self.page = page
        self.account = account
        self.handoff = handoff
        self.poster = poster
        isSignedIn = account != nil
        channels = account.flatMap { handoff?.directory(account: $0)?.channels } ?? []
        step = page.hasSomething ? .channels : .noLink
    }

    /// Channels matching the search, by group then channel name.
    public var shown: [(group: String, channels: [ShareChannel])] {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matching = channels.filter {
            words.isEmpty || $0.name.lowercased().contains(words) || $0.group.lowercased().contains(words)
        }
        let groups = Dictionary(grouping: matching, by: \.group)
        return groups.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { group in
            (group, (groups[group] ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
        }
    }

    public var canPostLink: Bool { page.url != nil && poster != nil }

    /// Checks the channel can still be posted in, then shows the post to approve.
    public func preview() async {
        guard let chosen, let poster, page.url != nil else { return }
        checking = .checking
        do {
            let allowed = try await poster.canPost(in: chosen.room)
            checking = .idle
            step = allowed ? .approve(chosen) : .accessLost(chosen)
        } catch SharePostingError.outOfDate {
            checking = .outOfDate
        } catch {
            checking = .failed
        }
    }

    public func changeChannel() {
        problem = nil
        checking = .idle
        step = .channels
    }

    public func post() async {
        guard case .approve(let channel) = step, let poster, let link = page.url, !posting else { return }
        posting = true
        problem = nil
        defer { posting = false }
        do {
            try await poster.post(note: note.trimmingCharacters(in: .whitespacesAndNewlines), link: link, in: channel.room)
            step = .finished("Posted to #\(channel.name)")
        } catch SharePostingError.outOfDate {
            problem = "It wasn’t posted. Open Totality so #\(channel.name) is up to date, then share again."
        } catch SharePostingError.noAccess {
            step = .accessLost(channel)
        } catch {
            problem = "It wasn’t posted. Check your connection and try again."
        }
    }

    /// Keeps the page for Reader, sealed on this iPhone until Totality next opens.
    public func saveToReader() {
        guard let account, let handoff else {
            problem = "Sign in to Totality to save to Reader."
            return
        }
        let title = page.title.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try handoff.enqueue(SharedLink(account: account, url: page.url, title: title.isEmpty ? (page.host.isEmpty ? "Saved page" : page.host) : title,
                                           selection: page.selection))
            step = .finished("Saved for Reader")
        } catch {
            problem = "It wasn’t saved. Try again."
        }
    }
}

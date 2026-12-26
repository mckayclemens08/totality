import Foundation
import TotalityCore

/// Something in a group Ask may read, once the person picks it.
public struct AskSourceOption: Identifiable, Equatable, Sendable, Hashable {
    public enum Kind: Hashable, Sendable {
        case doc(room: String)
        case wiki(channel: String, page: UUID)
        case chat(channel: String)
    }

    public let kind: Kind
    public let title: String
    public let detail: String
    /// Decision A6 (X25): view-only docs may only be read by the on-device Ask model.
    public var onDeviceOnly: Bool

    public init(kind: Kind, title: String, detail: String, onDeviceOnly: Bool = false) {
        self.kind = kind
        self.title = title
        self.detail = detail
        self.onDeviceOnly = onDeviceOnly
    }

    public var id: String {
        switch kind {
        case .doc(let room): "doc:" + room
        case .wiki(let channel, let page): "wiki:\(channel):\(page.uuidString)"
        case .chat(let channel): "chat:" + channel
        }
    }
}

struct AskSelection {
    var picked: [AskSourceOption] = []
    var once = false

    mutating func take() -> [AskSourceOption] {
        defer { if once { picked = [] } }
        return picked
    }
}

struct UnavailableAskSources: Error, Equatable {
    let remaining: [AskSourceOption]

    static func check(_ picked: [AskSourceOption], opened: [AskSource], matching original: [AskSource]? = nil) throws {
        let ids = Set(opened.filter { original?.contains($0) ?? true }.map(\.id))
        let remaining = picked.filter { ids.contains($0.id) }
        guard !remaining.isEmpty, remaining.count == picked.count else {
            throw Self(remaining: remaining)
        }
    }
}

/// Ask with sources in a group: only what this person can open, picked for one question at a time, and read
/// again on this phone right before each answer.
extension GroupsModel {
    static let askChatMessages = 200

    /// Docs, wiki pages and text channels this person can open in the group.
    public func askSourceOptions(in shown: Group) async -> [AskSourceOption] {
        guard let group = group(shown.room) else { return [] }
        var options: [AskSourceOption] = []
        if case .ready(let rows) = await loadedDocRows(in: group) {
            // A folder is one source, whatever it holds.
            var seen = Set<String>()
            for row in rows where row.problem == nil && row.accessLevel >= 0 && seen.insert(row.doc.room).inserted {
                options.append(AskSourceOption(
                    kind: .doc(room: row.doc.room), title: row.docTitle, detail: "\(group.name) · Doc",
                    onDeviceOnly: row.accessLevel == 0
                ))
            }
        }
        for channel in channels(of: group) where channel.kind == .wiki || channel.kind == .adminWiki {
            guard let wiki = try? await readWiki(channel, in: group) else { continue }
            for page in wiki.pages.values.sorted(by: { $0.order < $1.order }) {
                options.append(AskSourceOption(kind: .wiki(channel: channel.room, page: page.id), title: page.title,
                                               detail: "\(group.name) · Wiki"))
            }
        }
        for channel in channels(of: group) where channel.kind == .text {
            options.append(AskSourceOption(kind: .chat(channel: channel.room), title: "#" + channel.name,
                                           detail: "\(group.name) · Chat"))
        }
        return options
    }

    /// Require a new choice before answering with fewer sources.
    public func openAskSources(_ picked: [AskSourceOption], in shown: Group) async throws -> [AskSource] {
        guard !closed, let group = group(shown.room), ownRole(in: group) != nil,
              rooms.membership(in: group.room) == .joined else { throw UnavailableAskSources(remaining: []) }
        var sources: [AskSource] = []
        var chatIndex: SearchIndex?
        for option in picked {
            try Task.checkCancellation()
            switch option.kind {
            case .doc(let room):
                guard let doc = await docRows(in: group).first(where: { $0.doc.room == room })?.doc,
                      let kind = doc.docKind, let host = docHosts[kind],
                      let opened = try? await openDocState(doc, in: group), opened.accessLevel >= 0,
                      let export = host.export(room: doc.room, replay: opened.state.replay) else { continue }
                sources.append(AskSource(id: option.id, title: export.title, detail: option.detail, text: export.text))
            case .wiki(let channelRoom, let pageID):
                guard let channel = channels(of: group).first(where: { $0.room == channelRoom }),
                      let wiki = try? await readWiki(channel, in: group), let page = wiki.pages[pageID] else { continue }
                sources.append(AskSource(id: option.id, title: page.title, detail: option.detail, text: page.body))
            case .chat(let channelRoom):
                guard let channel = channels(of: group).first(where: { $0.room == channelRoom }),
                      rooms.membership(in: channel.room) == .joined else { continue }
                if chatIndex == nil { chatIndex = try? await searchStorage?()?.load(group.room) }
                let rows = (chatIndex?.rows.values ?? [:].values)
                    .filter { $0.id.room == channel.room && $0.kind == .messages && ($0.expires ?? .distantFuture) > Date() }
                    .sorted { $0.date < $1.date }
                    .suffix(Self.askChatMessages)
                guard !rows.isEmpty else { continue }
                // One passage per message, so a citation points at the message it came from.
                let parts = rows.map { "@\($0.author): \($0.text)" }
                sources.append(AskSource(id: option.id, title: option.title, detail: option.detail,
                                         text: parts.joined(separator: "\n\n"), parts: parts))
            }
        }
        try Task.checkCancellation()
        try UnavailableAskSources.check(picked, opened: sources)
        return sources
    }

    /// The group's doc list, loading it first when the Docs tab hasn't this session.
    private func loadedDocRows(in group: Group) async -> GroupDocsListState? {
        switch docsLoadState[group.room] {
        case .ready, .empty: break
        default: await loadDocs(in: group)
        }
        return docsLoadState[group.room]
    }

    private func docRows(in group: Group) async -> [GroupDocRowItem] {
        if case .ready(let rows) = await loadedDocRows(in: group) { return rows }
        return []
    }
}

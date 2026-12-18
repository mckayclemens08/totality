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

    public var id: String {
        switch kind {
        case .doc(let room): "doc:" + room
        case .wiki(let channel, let page): "wiki:\(channel):\(page.uuidString)"
        case .chat(let channel): "chat:" + channel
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
            for row in rows where row.problem == nil && row.accessLevel > 0 {
                options.append(AskSourceOption(kind: .doc(room: row.doc.room), title: row.title, detail: "\(group.name) · Doc"))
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

    /// Opens the picked sources for one answer. One that can no longer be opened is left out; if none can,
    /// this throws.
    public func openAskSources(_ picked: [AskSourceOption], in shown: Group) async throws -> [AskSource] {
        guard let group = group(shown.room), ownRole(in: group) != nil else { throw SharedRoomError.notAllowed }
        var sources: [AskSource] = []
        var chatIndex: SearchIndex?
        for option in picked {
            try Task.checkCancellation()
            switch option.kind {
            case .doc(let room):
                guard let doc = await docRows(in: group).first(where: { $0.doc.room == room })?.doc,
                      let kind = doc.docKind, let host = docHosts[kind],
                      let opened = try? await openDocState(doc, in: group), opened.accessLevel > 0,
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
        guard !sources.isEmpty else { throw SharedRoomError.failed("None of those sources can be opened right now.") }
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

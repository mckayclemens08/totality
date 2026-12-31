import Combine
import SwiftUI
import TotalityCore
import TotalityUI

struct GroupSearchView: View {
    let model: GroupsModel
    let group: Group
    let openWiki: (WikiPagePlace) -> Void
    let openDocument: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var session = SearchSession()
    @State private var page = SearchSession.Results()
    @State private var recentQueries: [String] = []
    @State private var activeQuery = ""
    @State private var limits: [SearchRow.Kind: Int] = [:]
    @State private var refreshID = 0
    @State private var store: GroupSearchStore?
    @State private var forum: Forum?
    @State private var selection: SearchRow?
    @State private var attempt = 0
    @State private var indexing = true
    @State private var failures = SearchFailures()
    private var failed: Bool { !failures.sources.isEmpty }
    @FocusState private var typing: Bool

    private var current: Group? { model.closed ? nil : model.group(group.room) ?? model.savedGroup(group.room) }

    private func accessibleDocs(_ group: Group) -> [GroupDoc] {
        guard model.ownRole(in: group) != nil, model.rooms.membership(in: group.room) == .joined else { return [] }
        return model.listedDocs(of: group).filter { !$0.pool }
    }

    private func allowed(_ group: Group) -> [GroupChannel] {
        if model.isSaved(group) { return model.shownChannels(of: group).filter { $0.kind != .voice && $0.kind != .text } }
        guard let role = model.ownRole(in: group), model.rooms.membership(in: group.room) == .joined else { return [] }
        return model.channels(of: group).filter {
            $0.kind != .voice && ($0.kind == .text || role >= .member)
                && ($0.kind != .adminWiki || role.manages) && model.rooms.membership(in: $0.room) == .joined
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            ModuleHeader("Search \(group.name)", backTitle: "Close", onBack: { dismiss() }) {
                if !recentQueries.isEmpty {
                    HeaderMenu("More for search", systemImage: "ellipsis") {
                        Button("Clear recent searches", systemImage: "clock.badge.xmark") { updateRecent(nil) }
                    }
                }
            }
            .padding(.bottom, Space.s1)
            SearchBox("Search \(group.name)", text: $query)
                .focused($typing)
                .onSubmit { remember() }
            if failed {
                StateBanner("Couldn't search \(failures.sources.joined(separator: ", ")).", systemImage: "exclamationmark.circle")
                HeaderPill("Try again") {
                    Task {
                        await model.load()
                        attempt += 1
                    }
                }
            } else if indexing {
                HStack(spacing: Space.s2) {
                    ProgressView()
                    Text("Indexing… \(page.count) items")
                        .font(Typeface.caption)
                        .foregroundStyle(Theme.current.textSecondary.color)
                }
                .accessibilityElement(children: .combine)
            }
            PageScroll {
                LazyVStack(alignment: .leading, spacing: Space.s3) {
                    if let current {
                        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            recent
                        } else {
                            results(in: current)
                        }
                    }
                }
            }
            .topScrollFade()
        }
        .headerPageInsets()
        .foregroundStyle(Theme.current.textPrimary.color)
        .background(Backdrop().ignoresSafeArea())
        .onAppear { typing = true }
        .onDisappear {
            if selection == nil, !query.isEmpty, current != nil { remember() }
        }
        .task(id: [attempt, model.forumRevision, model.refreshing ? 1 : 0]) {
            guard !model.refreshing else { indexing = true; return }
            await build()
        }
        .task(id: query) {
            do {
                if !query.isEmpty { try await Task.sleep(for: Motion.typingPause) }
                try Task.checkCancellation()
                activeQuery = query
                limits = [:]
                await refresh()
            } catch {}
        }
        .task(id: page.expiry) {
            guard let expiry = page.expiry else { return }
            do {
                try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow)))
                try Task.checkCancellation()
                await refresh()
            } catch {}
        }
        .onChange(of: current) {
            if current == nil { page = .init(); recentQueries = []; dismiss() }
        }
        .onChange(of: current.map(allowed) ?? []) { before, now in
            // A channel closed to this person while searching takes its results with it.
            if !Set(before).isSubset(of: now) { page = .init(); attempt += 1 }
        }
        .onReceive(NotificationCenter.default.publisher(for: GroupSearchStore.changed).receive(on: DispatchQueue.main)) { note in
            guard let source = note.object as? GroupSearchStore, source === store,
                  note.userInfo?["group"] as? String == group.room,
                  let room = note.userInfo?["room"] as? String,
                  let event = note.userInfo?["event"] as? String else { return }
            refreshID += 1
            page.hits = [:]
            let target = session
            Task {
                await target.remove(room: room, event: event)
                await refresh()
            }
        }
        .sheet(item: $selection, onDismiss: { model.linkedReply = nil; attempt += 1 }) { row in
            if let current, allowed(current).contains(where: { $0.room == row.id.room }),
               let id = UUID(uuidString: row.id.event) {
                switch row.kind {
                case .wiki: EmptyView()
                case .calendar: GroupEventDetail(model: model, group: current, id: id)
                case .forum:
                    ForumTopicView(model: model, group: current, forum: $forum,
                                   id: row.parent.flatMap(UUID.init(uuidString:)) ?? id)
                case .messages, .documents: EmptyView()
                }
            } else {
                EmptyCard("No longer available", systemImage: "lock")
            }
        }
    }

    @ViewBuilder private var recent: some View {
        if !recentQueries.isEmpty {
            SectionLabel("Recent")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Space.s2) {
                    ForEach(recentQueries, id: \.self) { value in
                        FilterPill(value, isSelected: false) { query = value; remember() }
                    }
                }
            }
            .scrollClipDisabled()
        } else if !indexing && !failed {
            EmptyCard("No recent searches", systemImage: "magnifyingglass")
        }
    }

    @ViewBuilder private func results(in group: Group) -> some View {
        let terms = page.terms
        let rooms = Set(allowed(group).map(\.room))
        let docs = Set(accessibleDocs(group).map(\.room))
        if page.hits.isEmpty && !indexing && !failed && query == activeQuery {
            EmptyCard("No results", systemImage: "magnifyingglass") {
                HeaderPill("Clear search") { query = ""; typing = true }
            }
        }
        let found = SearchRow.Kind.allCases.flatMap { kind in
            (page.hits[kind] ?? []).filter { (kind == .documents ? docs : rooms).contains($0.id.room) }
        }
        if !found.isEmpty {
            LazyVStack(spacing: Space.s3) {
                ForEach(found) { row in
                    Button { open(row) } label: {
                        HStack(spacing: Space.s3) {
                            Image(systemName: Self.symbol(row.kind)).font(Typeface.body).fixedIcon()
                                .frame(width: Space.s6).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: Space.s1) {
                                Text(row.label).font(Typeface.headline)
                                Text(snippet(row.text, terms)).font(Typeface.caption).lineLimit(2)
                            }
                            Spacer(minLength: Space.s2)
                            if row.kind == .messages {
                                Text(ActivitySections.when(row.date, now: .now)).font(Typeface.caption)
                                    .foregroundStyle(Theme.current.textSecondary.color)
                            } else {
                                Image(systemName: "chevron.right").font(Typeface.caption).fixedIcon().accessibilityHidden(true)
                            }
                        }
                        .multilineTextAlignment(.leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SoftPress())
                    .accessibilityHint("From @\(row.author)")
                    if row.id != found.last?.id { Divider() }
                }
            }
            .itemCard()
        }
        ForEach(SearchRow.Kind.allCases.filter { page.more.contains($0) }, id: \.self) { kind in
            HeaderPill("More \(kind.rawValue.lowercased())") {
                limits[kind, default: 50] += 50
                Task { await refresh() }
            }
        }
    }

    private static func symbol(_ kind: SearchRow.Kind) -> String {
        switch kind {
        case .messages: "number"
        case .documents: "doc.text"
        case .wiki: "book"
        case .calendar: "calendar"
        case .forum: "bubble"
        }
    }

    private func snippet(_ text: String, _ terms: [String]) -> AttributedString {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let first = terms.compactMap { text.range(of: $0, options: options)?.lowerBound }.min() ?? text.startIndex
        let start = text.index(first, offsetBy: -40, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(first, offsetBy: 120, limitedBy: text.endIndex) ?? text.endIndex
        let excerpt = (start == text.startIndex ? "" : "…") + String(text[start..<end])
            + (end == text.endIndex ? "" : "…")
        var result = AttributedString(excerpt)
        for term in terms {
            var cursor = excerpt.startIndex
            while cursor < excerpt.endIndex,
                  let match = excerpt.range(of: term, options: options, range: cursor..<excerpt.endIndex),
                  let range = Range(match, in: result) {
                result[range].font = Typeface.body.bold()
                result[range].backgroundColor = Theme.current.highlightStrong.color
                cursor = match.upperBound
            }
        }
        return result
    }

    private func open(_ row: SearchRow) {
        if row.kind == .documents {
            guard let current, accessibleDocs(current).contains(where: { $0.room == row.id.room }) else { return }
            remember()
            openDocument(row.id.room)
            return
        }
        guard let current, let channel = allowed(current).first(where: { $0.room == row.id.room }),
              row.expires.map({ $0 > .now }) ?? true,
              page.hits[row.kind]?.contains(where: { $0.id == row.id }) == true else { return }
        remember()
        if row.kind == .wiki, let id = UUID(uuidString: row.id.event) {
            openWiki(WikiPagePlace(channel: channel, id: id))
        } else if row.kind == .messages {
            dismiss()
            model.openSearchMessage?(channel.room, channel.name, row.id.event, row.parent)
        } else {
            model.linkedReply = row.kind == .forum && row.parent != nil ? UUID(uuidString: row.id.event) : nil
            selection = row
        }
    }

    private func remember() { updateRecent(query) }

    private func updateRecent(_ value: String?) {
        guard current != nil, let store, model.searchStorage?() === store else { return }
        Task {
            do {
                let queries = try await store.remember(value, in: group.room)
                if model.searchStorage?() === store { recentQueries = queries }
            } catch { failures.record("recent searches") }
        }
    }

    private func refresh() async {
        refreshID += 1
        let request = refreshID
        let result = await session.results(activeQuery, limits: limits)
        guard request == refreshID, !Task.isCancelled, let current,
              model.isSaved(current) || (store != nil && model.searchStorage?() === store) else { return }
        page = result
    }

    private func build() async {
        indexing = true
        failures = SearchFailures()
        refreshID += 1
        page = .init()
        defer { if !Task.isCancelled { indexing = false } }
        if let current, model.isSaved(current) {
            let worker = SearchSession(revision: 0)
            session = worker
            forum = model.savedForum(of: current)
            for channel in allowed(current) {
                switch channel.kind {
                case .wiki, .adminWiki: if let wiki = model.shownWiki(channel, in: current) { await worker.add(wiki, channel: channel) }
                case .calendar: if let calendar = model.shownCalendar(of: current) { await worker.add(calendar, channel: channel) }
                case .forum: if let forum { await worker.add(forum, channel: channel) }
                case .text, .voice, .doc: break
                }
            }
            await refresh()
            return
        }
        guard let current, let storage = model.searchStorage?() else {
            recentQueries = []
            failures.record(group.name)
            return
        }
        do {
            let channels = allowed(current)
            let previous = try await storage.restore(group.room, rooms: Set(channels.map(\.room)))
            try Task.checkCancellation()
            guard self.current != nil, model.searchStorage?() === storage else { throw SharedRoomError.notAllowed }
            store = storage
            let worker = SearchSession(revision: previous.revision)
            session = worker
            recentQueries = previous.recent
            if model.channelState(in: current) != .ready || current.listingIncomplete { failures.record(group.name) }
            for channel in current.channels where channel.kind != .voice && !channels.contains(channel) {
                // A channel closed to this person is no failure, and isn't named as one.
                guard model.rooms.membership(in: channel.room) == .joined,
                      let role = model.ownRole(in: current), role >= .member,
                      channel.kind != .adminWiki || role.manages else { continue }
                failures.record(channel.name)
            }
            try await SearchFailures.scan(channels) { channel in
                await worker.begin(channel)
                let locked: Bool
                do {
                    switch channel.kind {
                    case .wiki, .adminWiki:
                        let wiki = try await model.readWiki(channel, in: current)
                        await worker.add(wiki, channel: channel)
                        locked = wiki.hasUnreadable
                    case .calendar:
                        let calendar = try await model.calendar(in: current)
                        await worker.add(calendar, channel: channel)
                        locked = calendar.hasUnreadable
                    case .forum:
                        let loaded = try await model.forum(in: current)
                        try Task.checkCancellation()
                        forum = loaded
                        await worker.add(loaded, channel: channel)
                        locked = loaded.hasUnreadable
                    case .text:
                        guard let transcript = model.transcript else { throw SharedRoomError.notAllowed }
                        let builder = TranscriptIndex(channel: channel, previous: previous.rows)
                        try await transcript.scan(channel: channel.room) { lines in
                            try Task.checkCancellation()
                            guard let live = self.current, allowed(live).contains(channel),
                                  model.searchStorage?() === storage else { throw SharedRoomError.notAllowed }
                            await worker.append(await builder.rows(for: lines))
                            await refresh()
                        }
                        locked = false
                    case .voice, .doc: locked = false
                    }
                } catch {
                    await worker.finish()
                    await refresh()
                    throw error
                }
                await worker.finish()
                await refresh()
                return locked
            } failed: { channel in
                failures.record(channel.name)
            }
            try Task.checkCancellation()
            guard let live = self.current, model.searchStorage?() === storage,
                  Set(channels).isSubset(of: Set(allowed(live))) else { throw SharedRoomError.notAllowed }
            try await worker.commit(to: storage, group: group.room)
            for doc in accessibleDocs(live) {
                try Task.checkCancellation()
                do {
                    let opened = try await model.openDocState(doc, in: live)
                    // A copy since the gap covers what couldn't be read.
                    if opened.state.hasUncoveredGap { failures.record("Documents") }
                    guard let kind = doc.docKind, let host = model.docHosts[kind],
                          let export = host.export(room: doc.room, replay: opened.state.replay) else {
                        failures.record("Documents")
                        continue
                    }
                    try Task.checkCancellation()
                    await worker.addDocument(room: doc.room, export: export, history: opened.state.sanitizedHistory)
                    await refresh()
                } catch SharedRoomError.notAllowed {
                    continue
                } catch {
                    try Task.checkCancellation()
                    failures.record("Documents")
                }
            }
        } catch {
            if !Task.isCancelled { failures.record(group.name) }
        }
    }
}

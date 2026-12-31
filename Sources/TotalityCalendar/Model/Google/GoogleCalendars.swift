import Foundation
import TotalityCore

/// One of the account's calendars on this device: whether it's shown, where Google's changes were last
/// read up to, and its events. A calendar that's off keeps no events.
public struct GoogleCalendarState: Codable, Equatable, Sendable, Identifiable {
    public var info: GoogleCalendarInfo
    public var isOn: Bool
    var syncToken: String?
    var events: [String: GoogleCalendarEvent]
    var cancelledEventIDs: Set<String>?

    public var id: String { info.id }
}

/// Everything kept on this device about one connected Google account's calendars. It's sealed as one
/// blob, and the blob's name holds only an ID, so storage shows nothing about the account.
public struct GoogleCalendarAccount: Codable, Equatable, Sendable, Identifiable {
    public let address: String
    public var calendars: [GoogleCalendarState]
    public var syncedAt: Date?

    public var id: String { address }
}

/// What a sync of every connected account found.
public struct GoogleCalendarSync: Sendable, Equatable {
    public var accounts: [GoogleCalendarAccount] = []
    /// Accounts that couldn't be read this time, and why. What was kept from before still shows.
    public var problems: [String: GoogleCalendarProblem] = [:]
    /// Connected Google accounts that haven't allowed Calendar yet.
    public var needsAllowing: [String] = []
}

/// Google calendars (issue 76), with events on the person's own calendars changeable after one consent tap (issue 88). Google sign-in is the one shared in `TotalityCore`, so an
/// account already connected for Mail or Photos only needs one tap to allow Calendar. Events are kept
/// sealed on this device so the Calendar opens straight away and works offline. They never go to
/// Totality's server and aren't part of sync: each device reads Google itself.
public actor GoogleCalendars {
    public static let suffix = ".gcal"
    public static let sealedPurposes: [String: KeyPurpose] = [suffix: .googleCalendar, queueSuffix: .googleCalendar]
    /// How far either side of today a calendar is read the first time. Changes after that come with
    /// Google's sync token, wherever they are.
    static let reachBack: TimeInterval = 365 * 86_400
    static let reachAhead: TimeInterval = 2 * 365 * 86_400
    /// So one huge calendar can't fill the device.
    static let mostEvents = 20_000

    let accounts: GoogleAccounts?
    private let api: GoogleCalendarAPI?
    let store: any BlobStore
    let rootKey: ContentRootKey
    private let now: @Sendable () -> Date
    var isClosed = false
    var isSendingQueue = false

    /// `accounts` is nil when this build has no Google sign-in.
    public init(accounts: GoogleAccounts?, store: any BlobStore, rootKey: ContentRootKey, now: @escaping @Sendable () -> Date = { Date() }) {
        self.accounts = accounts
        api = accounts.map { GoogleCalendarAPI(signIn: $0.signIn) }
        self.store = store
        self.rootKey = rootKey
        self.now = now
    }

    public nonisolated var isAvailable: Bool { accounts != nil }

    /// Refuses all further writes, so nothing lands under the old key during a key move.
    public func close() {
        isClosed = true
    }

    // MARK: Connecting

    /// Google's page to allow Calendar. With an account already connected for something else, it's one
    /// tap there instead of signing in again.
    public func authorization(for account: String? = nil) -> GoogleAuthorization? {
        accounts?.authorization(for: [GoogleCalendarAPI.scope], account: account)
    }

    /// Finishes on Google's page. The person can untick Calendar there, which is said, not ignored.
    public func finish(_ authorization: GoogleAuthorization, callback: URL) async throws -> String {
        guard let accounts else { throw GoogleCalendarProblem.unexpected }
        let connection: GoogleConnection
        do {
            connection = try await accounts.finish(authorization, callback: callback)
        } catch GoogleSignInError.cancelled {
            throw CancellationError()
        } catch {
            throw GoogleCalendarProblem.from(error)
        }
        guard connection.allows([GoogleCalendarAPI.scope]) else { throw GoogleCalendarProblem.notAllowed }
        return connection.address
    }

    /// What Disconnecting this account also ends, for the screen to say first.
    public func alsoEnds(_ address: String) -> Set<GoogleUse> {
        guard let connection = try? accounts?.connection(address) else { return [] }
        return GoogleUse.uses(of: connection.granted).subtracting([.calendar])
    }

    /// Takes Totality's access back at Google, which ends it for Mail and Photos on this account too,
    /// and forgets the account's calendars on this device.
    public func disconnect(_ address: String) async {
        try? await accounts?.disconnect(address)
        try? store.delete(Self.name(address))
        discardQueued(account: address)
    }

    // MARK: What's kept

    /// What's kept for every connected account, without asking Google. One that won't open is left out
    /// and fetched again on the next sync.
    public func kept() -> [GoogleCalendarAccount] {
        let connected = (try? accounts?.connections()) ?? []
        return connected.compactMap { try? load($0.address) }
    }

    /// The events to show between two moments, from the calendars that are on.
    public func events(from start: Date, to end: Date, display: Calendar? = nil) -> [DeviceEvent] {
        Self.events(in: kept(), from: start, to: end, editable: editableAccounts(), display: display)
    }

    /// Events from every connected account, or nil when any of them can't be read right now, so a free/busy
    /// reply never says someone is free because a calendar didn't open.
    public func eventsFromEveryAccount(from start: Date, to end: Date) -> [DeviceEvent]? {
        guard let connected = try? accounts?.connections() ?? [] else { return nil }
        var kept: [GoogleCalendarAccount] = []
        for connection in connected {
            guard let account = try? load(connection.address) else { return nil }
            kept.append(account)
        }
        return Self.events(in: kept, from: start, to: end, editable: editableAccounts(), display: nil)
    }

    func events(inviteUID: String) -> [DeviceEvent] {
        Self.events(in: kept(), from: .distantPast, to: .distantFuture, editable: editableAccounts(), inviteUID: inviteUID)
    }

    func connectionEvent(_ id: String) -> (event: DeviceEvent?, cancelled: Bool) {
        Self.connectionEvent(id, in: kept(), editable: editableAccounts())
    }

    /// How an event is known in the schedule, and to this device's own alerts for it.
    static func deviceID(account: String, calendar: String, event: String) -> String {
        "google-\(UUID(derivedFrom: "\(account)\n\(calendar)\n\(event)").uuidString.lowercased())"
    }

    static func events(
        in accounts: [GoogleCalendarAccount], from start: Date, to end: Date,
        editable: Set<String> = [], display: Calendar? = nil, inviteUID: String? = nil
    ) -> [DeviceEvent] {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        let allDayStart = display.map { CalendarDay(start, in: $0).start(in: utc) } ?? start
        let allDayEnd = display.map { CalendarDay(end, in: $0).start(in: utc) } ?? end
        var found: [DeviceEvent] = []
        for account in accounts {
            for calendar in account.calendars where calendar.isOn {
                for event in calendar.events.values {
                    if let inviteUID, event.inviteUID != inviteUID { continue }
                    let first = event.isAllDay ? allDayStart : start
                    let last = event.isAllDay ? allDayEnd : end
                    guard event.start < last,
                          event.isAllDay ? event.end.addingTimeInterval(86_400) > first
                            : (event.end > first || (event.start == event.end && event.start >= first)) else { continue }
                    found.append(deviceEvent(event, calendar: calendar, account: account.address, editable: editable))
                }
            }
        }
        return found
    }

    static func event(withID id: String, in accounts: [GoogleCalendarAccount], editable: Set<String>) -> DeviceEvent? {
        connectionEvent(id, in: accounts, editable: editable).event
    }

    static func connectionEvent(_ id: String, in accounts: [GoogleCalendarAccount], editable: Set<String>)
        -> (event: DeviceEvent?, cancelled: Bool) {
        var cancelled = false
        for account in accounts {
            for calendar in account.calendars where calendar.isOn {
                func matches(_ eventID: String) -> Bool {
                    deviceID(account: account.address, calendar: calendar.id, event: eventID) == id
                }
                if let eventID = calendar.events.keys.first(where: matches), let event = calendar.events[eventID] {
                    return (deviceEvent(event, calendar: calendar, account: account.address, editable: editable), false)
                }
                if calendar.cancelledEventIDs?.contains(where: matches) == true { cancelled = true }
            }
        }
        return (nil, cancelled)
    }

    private static func deviceEvent(_ event: GoogleCalendarEvent, calendar: GoogleCalendarState, account: String,
                                    editable: Set<String>) -> DeviceEvent {
        let canEdit = calendar.info.isOwned && editable.contains(account)
        return DeviceEvent(
            id: deviceID(account: account, calendar: calendar.id, event: event.id),
            title: event.title, location: event.location, notes: event.notes,
            start: event.start, end: event.end, isAllDay: event.isAllDay,
            calendarTitle: calendar.info.title, origin: .google(account: account, link: event.link),
            google: GoogleEventKey(
                account: account, calendar: calendar.id, calendarTitle: calendar.info.title, event: event,
                canEdit: canEdit, canAllowEditing: calendar.info.isOwned && !canEdit
            )
        )
    }

    // MARK: Changing events (issue 88)

    /// Accounts that allow Totality to change events on their own calendars.
    public func editableAccounts() -> Set<String> {
        let connected = (try? accounts?.connections()) ?? []
        return Set(connected.filter { $0.allows([GoogleCalendarAPI.editScope]) }.map(\.address))
    }

    /// Google's page to allow editing, one tap on the account already connected (issue 88).
    public func editingAuthorization(for account: String) -> GoogleAuthorization? {
        accounts?.authorization(for: [GoogleCalendarAPI.scope, GoogleCalendarAPI.editScope], account: account)
    }

    /// Finishes on Google's page. Unticking editing there is said, not ignored.
    public func finishEditing(_ authorization: GoogleAuthorization, callback: URL) async throws {
        guard let accounts else { throw GoogleCalendarProblem.unexpected }
        let connection: GoogleConnection
        do {
            connection = try await accounts.finish(authorization, callback: callback)
        } catch GoogleSignInError.cancelled {
            throw CancellationError()
        } catch {
            throw GoogleCalendarProblem.from(error)
        }
        guard connection.allows([GoogleCalendarAPI.editScope]) else { throw GoogleCalendarProblem.notAllowed }
    }

    /// The person's own calendars on accounts that allow editing, for the editor's calendar picker.
    public func targets() -> [GoogleTarget] {
        let editable = editableAccounts()
        return kept().filter { editable.contains($0.address) }.flatMap { account in
            account.calendars.filter { $0.info.isOwned && $0.isOn }.map {
                GoogleTarget(account: account.address, calendar: $0.id, title: $0.info.title)
            }
        }
    }

    /// Adds an event to one of the person's own calendars. Only ever called from their press on the
    /// confirm sheet (issue 88, decision 2).
    /// With an `id`, sending the same one again adds nothing more.
    public func create(_ body: GoogleEventBody, in target: GoogleTarget, id: UUID? = nil) async throws {
        let (api, token) = try await writer(target.account, calendar: target.calendar)
        do {
            try await api.insert(
                body, id: id.map { $0.uuidString.lowercased().replacingOccurrences(of: "-", with: "") },
                calendar: target.calendar, accessToken: token
            )
        } catch is GoogleEventExists {}
        _ = try? await sync(target.account)
    }

    /// Changes one occurrence, it and the later ones, or all of a repeating event. A repeating one moves by
    /// however much the opened occurrence moved, in the series' own zone.
    /// `reverting` is how many later changed occurrences the person agreed to set back to the series.
    public func update(_ key: GoogleEventKey, with body: GoogleEventBody, scope: EditScope, reverting: Int = 0) async throws {
        let (api, token) = try await writer(key.account, calendar: key.calendar)
        var scope = scope
        if scope == .thisAndLater, let seriesID = key.event.seriesID {
            if body.json(changedFrom: key.event).isEmpty { return }
            if try await splitSeries(key, seriesID: seriesID, with: body, reverting: reverting, api: api, token: token) {
                _ = try? await sync(key.account)
                return
            }
            scope = .allOccurrences
        }
        if scope == .allOccurrences, let seriesID = key.event.seriesID {
            try await checkVersion(key, api: api, token: token)
            let series = try await api.series(calendar: key.calendar, event: seriesID, accessToken: token)
            let zone = series.isAllDay ? TimeZone.gmt : series.timeZone ?? body.timeZone
            var moved = body
            moved.start = SeriesShift(from: key.event.start, in: zone, to: body.start, in: zone)(series.start)
            moved.end = moved.start.addingTimeInterval(body.end.timeIntervalSince(body.start))
            if let zone = series.timeZone { moved.timeZone = zone }
            let original = GoogleCalendarEvent(
                id: seriesID, title: key.event.title, location: key.event.location, notes: key.event.notes,
                start: series.start, end: series.end, isAllDay: series.isAllDay, link: nil
            )
            try await api.patch(moved, from: original, calendar: key.calendar, event: seriesID, etag: series.etag, accessToken: token)
        } else {
            try await api.patch(body, from: key.event, calendar: key.calendar, event: key.event.id, etag: key.event.etag, accessToken: token)
        }
        _ = try? await sync(key.account)
    }

    /// Moves an event, the later part of a repeating one, or all of it, to Google Calendar's bin.
    public func delete(_ key: GoogleEventKey, scope: EditScope) async throws {
        let (api, token) = try await writer(key.account, calendar: key.calendar)
        var scope = scope
        if scope == .thisAndLater, let seriesID = key.event.seriesID {
            if try await splitSeries(key, seriesID: seriesID, with: nil, api: api, token: token) {
                _ = try? await sync(key.account)
                return
            }
            scope = .allOccurrences
        }
        if scope == .allOccurrences, let seriesID = key.event.seriesID {
            try await checkVersion(key, api: api, token: token)
            let series = try await api.series(calendar: key.calendar, event: seriesID, accessToken: token)
            try await api.delete(calendar: key.calendar, event: seriesID, etag: series.etag, accessToken: token)
        } else {
            try await api.delete(calendar: key.calendar, event: key.event.id, etag: key.event.etag, accessToken: token)
        }
        _ = try? await sync(key.account)
    }

    /// Only the person's own calendar, on an account that allowed editing.
    func writer(_ address: String, calendar: String) async throws -> (GoogleCalendarAPI, String) {
        guard let accounts, let api else { throw GoogleCalendarProblem.unexpected }
        guard !isClosed else { throw CalendarError.closed }
        guard let kept = try load(address), kept.calendars.contains(where: { $0.id == calendar && $0.info.isOwned }) else {
            throw GoogleCalendarProblem.notAllowed
        }
        do {
            return (api, try await accounts.accessToken(address, for: [GoogleCalendarAPI.editScope]))
        } catch {
            throw GoogleCalendarProblem.from(error)
        }
    }

    public func setOn(_ isOn: Bool, calendar: String, account address: String) throws {
        guard !isClosed else { throw CalendarError.closed }
        guard var account = try load(address), let index = account.calendars.firstIndex(where: { $0.id == calendar }) else { return }
        account.calendars[index].isOn = isOn
        if !isOn {
            // Nothing is kept from a calendar that's off. Turning it on again reads it fresh.
            account.calendars[index].events = [:]
            account.calendars[index].cancelledEventIDs = nil
            account.calendars[index].syncToken = nil
        }
        try save(account)
    }

    // MARK: Syncing

    /// Reads every connected account's calendars from Google. Only changes come back after the first
    /// time, so this is quick enough to run whenever the Calendar opens or is pulled down.
    public func sync() async -> GoogleCalendarSync {
        var result = GoogleCalendarSync()
        guard let accounts, let connections = try? accounts.connections() else { return result }
        // An account disconnected elsewhere, like from Mail, leaves nothing of its calendars behind.
        let connected = Set(connections.map { Self.name($0.address) })
        for name in (try? store.names()) ?? [] where name.hasSuffix(Self.suffix) && !connected.contains(name) {
            try? store.delete(name)
        }
        // Nothing waits for an account that was disconnected.
        for change in queued() where !connected.contains(Self.name(change.account)) { discard(change.id) }
        for connection in connections {
            guard connection.allows([GoogleCalendarAPI.scope]) else {
                result.needsAllowing.append(connection.address)
                continue
            }
            do {
                result.accounts.append(try await sync(connection.address))
            } catch {
                result.problems[connection.address] = GoogleCalendarProblem.from(error)
                if let kept = try? load(connection.address) { result.accounts.append(kept) }
            }
        }
        return result
    }

    func sync(_ address: String) async throws -> GoogleCalendarAccount {
        guard let accounts, let api else { throw GoogleCalendarProblem.unexpected }
        guard !isClosed else { throw CalendarError.closed }
        let token = try await accounts.accessToken(address, for: [GoogleCalendarAPI.scope])
        let listed = try await api.calendars(accessToken: token)
        let before = (try? load(address)) ?? GoogleCalendarAccount(address: address, calendars: [], syncedAt: nil)
        var account = GoogleCalendarAccount(address: address, calendars: [], syncedAt: before.syncedAt)
        for info in listed {
            // A calendar seen for the first time is on, unless it's one someone else publishes, like holidays.
            var state = before.calendars.first { $0.id == info.id }
                ?? GoogleCalendarState(info: info, isOn: !info.isSubscribed, syncToken: nil, events: [:])
            state.info = info
            if state.isOn { state = try await refresh(state, api: api, accessToken: token) }
            account.calendars.append(state)
        }
        account.calendars.sort { ($0.info.isPrimary ? 0 : 1, $0.info.isSubscribed ? 1 : 0, $0.info.title) < ($1.info.isPrimary ? 0 : 1, $1.info.isSubscribed ? 1 : 0, $1.info.title) }
        account.syncedAt = now()
        guard !isClosed else { throw CalendarError.closed }
        try save(account)
        return account
    }

    /// One calendar's changes since its sync token, or all of it when there's none or Google says the
    /// token is too old.
    private func refresh(_ state: GoogleCalendarState, api: GoogleCalendarAPI, accessToken: String) async throws -> GoogleCalendarState {
        do {
            return try await read(state, api: api, accessToken: accessToken)
        } catch is GoogleSyncExpired {
            var fresh = state
            fresh.syncToken = nil
            fresh.events = [:]
            return try await read(fresh, api: api, accessToken: accessToken)
        }
    }

    private func read(_ state: GoogleCalendarState, api: GoogleCalendarAPI, accessToken: String) async throws -> GoogleCalendarState {
        var state = state
        if state.syncToken == nil { state.events = [:] }
        let current = now()
        var page: String?
        var pages = 0
        repeat {
            let answer = try await api.events(
                calendar: state.id, syncToken: state.syncToken, page: page,
                from: current.addingTimeInterval(-Self.reachBack), to: current.addingTimeInterval(Self.reachAhead), accessToken: accessToken
            )
            if !answer.cancelled.isEmpty {
                state.cancelledEventIDs = (state.cancelledEventIDs ?? []).union(answer.cancelled)
                for id in answer.cancelled { state.events[id] = nil }
            }
            state.cancelledEventIDs?.subtract(answer.changed.map(\.id))
            for event in answer.changed where state.events[event.id] != nil || state.events.count < Self.mostEvents {
                state.events[event.id] = event
            }
            page = answer.nextPage
            pages += 1
            if page == nil {
                guard let next = answer.nextSync else { throw GoogleCalendarProblem.unexpected }
                state.syncToken = next
            }
        } while page != nil && pages < 50
        if page != nil { throw GoogleCalendarProblem.unexpected }
        return state
    }

    // MARK: Sealed blobs

    static func objectID(_ address: String) -> UUID {
        UUID(derivedFrom: "totality.calendar.google.\(address.lowercased())")
    }

    static func name(_ address: String) -> String {
        objectID(address).uuidString.lowercased() + suffix
    }

    private func load(_ address: String) throws -> GoogleCalendarAccount? {
        let id = Self.objectID(address)
        guard let sealed = try store.read(Self.name(address)) else { return nil }
        let account = try JSONDecoder().decode(
            GoogleCalendarAccount.self, from: ContentCipher.open(sealed, key: rootKey.objectKey(for: id, purpose: .googleCalendar), objectID: id)
        )
        guard account.address == address.lowercased() else { throw CalendarError.mismatched }
        return account
    }

    private func save(_ account: GoogleCalendarAccount) throws {
        let id = Self.objectID(account.address)
        let sealed = try ContentCipher.seal(
            JSONEncoder().encode(account), key: rootKey.objectKey(for: id, purpose: .googleCalendar), objectID: id
        )
        try store.write(sealed, as: Self.name(account.address))
    }
}

import Foundation
import TotalityUI
import Observation
import TotalityCore

/// Hiking's state for its screens and its home tile (issue 240). What's saved opens at once from the sealed
/// log; trails nearby come from OpenStreetMap only when the person opens Nearby or pulls to refresh.
@MainActor
@Observable
public final class HikingModel {
    public enum Phase: Equatable { case loading, ready, failed }

    /// Where the Nearby list stands.
    public enum NearbyState: Equatable {
        case idle, loading, ready, offline, failed
        /// Location is off for Totality. Saved trails and recording still need it, so the screen says how.
        case noLocation, locationUnavailable
    }

    /// A hike being recorded.
    public struct Recording: Equatable {
        public var startedAt: Date
        public var trail: Trail?
        public var track = TrackBuilder()
        /// Times the trail's climb, if it has one. Personal bests count even with ranked off.
        public var timer: ClimbTimer?
        /// Whether this hike's time goes on boards. Off unless ranked is on.
        public var includeOnBoards = false
        public var title: String { trail?.name ?? "Hike" }
    }

    public internal(set) var phase = Phase.loading
    public private(set) var nearby: [Trail] = []
    public private(set) var nearbyState = NearbyState.idle
    /// Everything on the device, the ones waiting out their Undo included.
    var allSaved: [Trail] = []
    var allGroups: [HikeGroup] = []
    var allTemplates: [TripTemplate] = []
    @ObservationIgnored var held = HeldDeletions("hiking")
    public var saved: [Trail] { allSaved.filter { !held.hides("trail:" + $0.id) } }
    public var groups: [HikeGroup] { allGroups.filter { !held.hides("group:" + $0.id.uuidString) } }
    public var templates: [TripTemplate] { allTemplates.filter { !held.hides("template:" + $0.id.uuidString) } }
    public internal(set) var templatesState = Phase.loading
    public internal(set) var unreadableTemplates = 0
    /// Set when a task asks to open its trip's template.
    var requestedTemplate: UUID?
    /// The Calendar and Tasks, handed over by the app for trips made from templates.
    @ObservationIgnored public var eventMaker: (any EventMaker)?
    @ObservationIgnored public var taskMaker: (any TaskMaker)?
    /// Hikes on disk that wouldn't open, which Statistics says are left out of its totals.
    public internal(set) var unreadableHikes = 0
    /// A GPX file handed to Totality from Files or a share sheet, waiting for the import screen.
    public var pendingImport: URL?
    private(set) var importsClosed = false

    /// Invalidates any staged file and any preview of it before closing the old account's log.
    public func cancelImports() {
        pendingImport = nil
        importsClosed = true
    }
    public internal(set) var hikes: [Hike] = [] {
        didSet { if hikes != oldValue { groupFiguresChanged() } }
    }
    /// Whether another module has written this hike to Apple Health. The app lends the answer.
    @ObservationIgnored public var isInHealth: (@MainActor (String) async -> Bool)?
    /// Lets the app ask Health to reread the local activity list.
    @ObservationIgnored public var onHikesChanged: (() -> Void)?
    public private(set) var here: GeoPoint?
    /// When the list of trails on screen was fetched.
    public private(set) var nearbyFetchedAt: Date?
    #if DEBUG
    /// Which approved screen `-show hiking -at` opens, over invented data.
    public var debugPage: String?
    /// The sample's board, shown in place of the server's.
    var debugBoard: [BoardEntry]?
    #endif
    public private(set) var recording: Recording?
    /// An unfinished hike recovered from the sealed draft written while walking (GAP-75).
    public private(set) var recoverableRecording: RecordingDraft?
    /// A hike deleted in the last few seconds, which Undo brings back.
    public private(set) var recentlyDeleted: Hike?
    /// When the hike in `recentlyDeleted` goes for good.
    public private(set) var undoUntil: Date?
    public var notice: String?
    /// Something asked for from search: a hike's UUID or a trail's OpenStreetMap ID.
    public var requestedItem: String?
    private(set) var requestedHike: UUID?

    public func requestHike(_ ref: ContentRef) {
        guard ref.module == .hiking, ref.kind == .hike, ref.keyRef == .crk(objectID: ref.id) else { return }
        requestedHike = ref.id
    }

    func takeRequestedHike() -> Hike? {
        guard phase == .ready, let id = requestedHike else { return nil }
        requestedHike = nil
        guard let hike = hikes.first(where: { $0.id == id }) else {
            notice = "This hike is no longer here."
            return nil
        }
        return hike
    }
    public var units: HikeUnits
    public var placeForecaster: (any PlaceForecastProvider)?
    /// Starts a Social post through the app, which hands it to Social's composer. Nothing posts from here.
    public var onShare: (@MainActor (PostDraft) -> Void)?
    /// Totality's board server, when signed in.
    @ObservationIgnored public var boards: (any HikeBoardService)?
    /// Ranked settings as last read from the server; nil until read.
    public internal(set) var ranked: RankedSettings? {
        didSet { if ranked?.enabled != oldValue?.enabled { groupFiguresChanged() } }
    }
    /// Groups, handed over by the app for their boards, totals and calendars.
    @ObservationIgnored public var groupHiking: (any GroupHiking)?
    /// The groups as last read.
    public internal(set) var hikingGroups: [HikingGroup] = []
    @ObservationIgnored var keptGroupChoices: [String: [String]] = [:]
    @ObservationIgnored var groupTurn: Task<Void, Never>?
    /// Where ranked settings are kept on this iPhone (per account), so they hold offline.
    @ObservationIgnored public var rankedDefaults: UserDefaults?
    @ObservationIgnored var sendingTimes = false

    /// Why the hike being recorded isn't reaching this iPhone, after two saves in a row failed.
    public internal(set) var saveWarning: String?
    @ObservationIgnored private var failedDraftSaves = 0
    @ObservationIgnored var log: HikeLog?
    @ObservationIgnored private let trails: OverpassTrails
    @ObservationIgnored private let elevation: OpenMeteoElevation
    @ObservationIgnored private let location: (any HikeLocating)?
    @ObservationIgnored let now: @Sendable () -> Date
    @ObservationIgnored private var deleting: Task<Void, Never>?
    @ObservationIgnored private var draftSaveTask: Task<Void, Never>?
    @ObservationIgnored private var pointsSinceDraftSave = 0
    @ObservationIgnored private var lastDraftSave: Date?
    @ObservationIgnored private var lookingUp: Set<String> = []

    /// Persist active hikes at least every 5 accepted points or 20 seconds so a crash loses under a minute.
    public static let draftSavePoints = 5
    public static let draftSaveInterval: TimeInterval = 20

    /// How long without a fix before the recording screen says the signal is gone.
    public static let signalLostAfter: TimeInterval = 30

    /// How long Undo stays after a delete.
    public static var undoSeconds: Double { NoticeDuration.undo }
    /// How much of each end of a route is left off a shared picture.
    public static let privacyTrim = GPXExport.endTrim
    /// What a shared picture leaves off each end: the ranked trim when that's set and longer.
    public var shareTrim: Double { max(Self.privacyTrim, ranked.map { Double($0.trimMetres) } ?? 0) }

    public init(
        log: HikeLog?, trails: OverpassTrails = OverpassTrails(), elevation: OpenMeteoElevation = OpenMeteoElevation(),
        location: (any HikeLocating)?, units: HikeUnits = HikeUnits(locale: .autoupdatingCurrent),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.log = log
        self.trails = trails
        self.elevation = elevation
        self.location = location
        self.units = units
        self.now = now
        wireHeld()
    }

    // MARK: Loading

    public func load() async {
        guard let log else {
            phase = .failed
            return
        }
        let loaded = await log.hikes()
        hikes = loaded.filter { $0.id != recentlyDeleted?.id }
        allSaved = await log.savedTrails()
        allGroups = await log.groups()
        allTemplates = await log.templates()
        unreadableTemplates = await log.unreadableTemplateCount()
        templatesState = .ready
        unreadableHikes = await log.unreadableHikeCount()
        restoreRanked()
        if let cached = await log.nearby() {
            nearby = cached.trails
            here = cached.around
            nearbyFetchedAt = cached.fetchedAt
            nearbyState = .ready
        }
        if recording == nil, recoverableRecording == nil {
            recoverableRecording = await log.loadDraft()
        }
        phase = .ready
        await held.finishLeftOver()
        if boards != nil { Task { _ = await loadRanked() } }
    }

    /// Trails near where the person is: the sealed list if it's fresh and near, else a new one from
    /// OpenStreetMap. `force` is a pull to refresh.
    public func loadNearby(force: Bool = false) async {
        guard phase == .ready, let log, nearbyState != .loading else { return }
        guard let location else {
            nearbyState = .noLocation
            return
        }
        nearbyState = .loading
        guard let found = await location.currentLocation() else {
            nearbyState = location.access == .denied ? .noLocation : .locationUnavailable
            return
        }
        // A pull asks again only for the area already on screen. Going back to one already kept asks nothing.
        let sameArea = self.here.map { $0.rough.distance(to: found.rough) < NearbyTrails.areaRadius } ?? false
        if !force || !sameArea, let cached = await log.nearby(around: found), cached.isFresh(at: now(), near: found) {
            show(cached.trails, around: found, fetchedAt: cached.fetchedAt)
            return
        }
        do {
            let list = try await trails.trails(near: found)
            let fetched = now()
            show(list, around: found, fetchedAt: fetched)
            try? await log.keep(NearbyTrails(around: found.rough, fetchedAt: fetched, trails: list))
        } catch HikingError.offline {
            nearbyState = .offline
        } catch {
            nearbyState = error.isStop ? .idle : .failed
        }
    }

    private func show(_ list: [Trail], around: GeoPoint, fetchedAt: Date) {
        nearby = list
        here = around
        nearbyFetchedAt = fetchedAt
        nearbyState = .ready
    }

    public func pull() async {
        await loadNearby(force: true)
    }

    /// The trail as best known: the saved copy, with its profile, before the one in the list.
    public func trail(_ id: String) -> Trail? {
        saved.first { $0.id == id } ?? nearby.first { $0.id == id }
    }

    public func isSaved(_ trail: Trail) -> Bool { saved.contains { $0.id == trail.id } }

    /// Looks up a trail's elevation profile once, and keeps it with the trail.
    public func lookUpProfile(_ trail: Trail) async {
        guard !trail.isImported, self.trail(trail.id)?.profile == nil, !lookingUp.contains(trail.id) else { return }
        lookingUp.insert(trail.id)
        defer { lookingUp.remove(trail.id) }
        guard let profile = try? await elevation.profile(of: trail) else { return }
        if let index = nearby.firstIndex(where: { $0.id == trail.id }) {
            nearby[index].profile = profile
            if let here { try? await log?.keep(NearbyTrails(around: here.rough, fetchedAt: nearbyFetchedAt ?? now(), trails: nearby)) }
        }
        if let index = allSaved.firstIndex(where: { $0.id == trail.id }) {
            allSaved[index].profile = profile
            try? await log?.save(allSaved[index])
        }
    }

    // MARK: Saving trails for offline use

    /// Keeps the trail's route, profile and details sealed on the iPhone, so it opens with no signal.
    public func save(_ trail: Trail) async {
        var kept = self.trail(trail.id) ?? trail
        kept.savedAt = now()
        do {
            try await log?.save(kept)
            held.release("trail:" + kept.id)
            allSaved.removeAll { $0.id == kept.id }
            allSaved.insert(kept, at: 0)
            notice = "Saved \(kept.name) for offline use"
        } catch {
            notice = "\(kept.name) couldn't be saved on this iPhone"
        }
    }

    public func forget(_ trail: Trail) async {
        try? await log?.forget(trail: trail.id)
        allSaved.removeAll { $0.id == trail.id }
    }

    // MARK: Removing with Undo

    public func forgetWithUndo(_ trail: Trail) {
        held.hold("trail:" + trail.id, said: "Removed “\(trail.name)”")
    }

    public func deleteGroupWithUndo(_ group: HikeGroup) {
        held.hold("group:" + group.id.uuidString, said: "Deleted “\(group.name)”")
    }

    public func deleteTemplateWithUndo(_ template: TripTemplate) {
        held.hold("template:" + template.id.uuidString, said: "Deleted “\(template.displayName)”")
    }

    func use(_ deletions: HeldDeletions) {
        held = deletions
        wireHeld()
    }

    private func wireHeld() {
        held.delete = { [weak self] key in
            guard let self, let log, phase == .ready, let colon = key.firstIndex(of: ":") else { return false }
            let id = String(key[key.index(after: colon)...])
            switch key[..<colon] {
            case "trail":
                guard (try? await log.forget(trail: id)) != nil else { return false }
                allSaved.removeAll { $0.id == id }
            case "group":
                guard let group = allGroups.first(where: { $0.id.uuidString == id }) else { return true }
                await deleteGroup(group)
                return await log.groups().allSatisfy { $0.id != group.id }
            default:
                guard let uuid = UUID(uuidString: id), (try? await log.delete(template: uuid)) != nil else { return false }
                allTemplates.removeAll { $0.id == uuid }
            }
            return true
        }
    }

    // MARK: Recording

    public var locationAccess: HikeLocationAccess { location?.access ?? .denied }

    public func startRecording(on trail: Trail? = nil) {
        // Never overwrite an unresolved recovered hike draft (GAP-75).
        guard recording == nil, recoverableRecording == nil, let location else { return }
        recording = Recording(startedAt: now(), trail: trail)
        if let trail, let climb = TimedClimb.of(self.trail(trail.id) ?? trail) {
            recording?.timer = ClimbTimer(climb: climb)
            recording?.includeOnBoards = ranked?.enabled == true && TimedClimb.boardRef(trail) != nil
        }
        pointsSinceDraftSave = 0
        lastDraftSave = nil
        draftSaved(nil)
        scheduleDraftSave()
        location.start { [weak self] point, accuracy, time in
            self?.take(point, accuracy: accuracy, at: time)
        }
    }

    func take(_ point: GeoPoint, accuracy: Double, at time: Date) {
        guard recording != nil else { return }
        if let current = recording, !current.track.isPaused, accuracy >= 0, accuracy <= TrackBuilder.worstAccuracy, point.isValid {
            recording?.timer?.take(point, at: time)
        }
        let kept = recording?.track.add(point, accuracy: accuracy, at: time) ?? false
        if kept {
            pointsSinceDraftSave += 1
            let dueByTime = lastDraftSave.map { time.timeIntervalSince($0) >= Self.draftSaveInterval } ?? true
            if pointsSinceDraftSave >= Self.draftSavePoints || dueByTime {
                scheduleDraftSave(at: time)
            }
        }
    }

    public func setIncludeOnBoards(_ include: Bool) {
        recording?.includeOnBoards = include && ranked?.enabled == true
        scheduleDraftSave()
    }

    public func pause() {
        recording?.track.pause()
        recording?.timer?.paused()
        scheduleDraftSave()
    }
    public func resume() {
        recording?.track.resume()
        scheduleDraftSave()
    }

    /// Rebuilds the active recording from the sealed draft saved before a crash or force-quit.
    public func resumeRecoveredRecording() {
        guard recording == nil, let draft = recoverableRecording else { return }
        recoverableRecording = nil
        var restored = Recording(startedAt: draft.startedAt, trail: draft.trail)
        restored.track = TrackBuilder(segments: draft.segments, movingSeconds: draft.movingSeconds, isPaused: draft.isPaused)
        restored.includeOnBoards = draft.includeOnBoards && ranked?.enabled == true
        if let trail = draft.trail, let climb = TimedClimb.of(self.trail(trail.id) ?? trail) {
            restored.timer = ClimbTimer(climb: climb)
        }
        recording = restored
        draftSaved(nil)
        pointsSinceDraftSave = 0
        lastDraftSave = draft.updatedAt
        location?.start { [weak self] point, accuracy, time in
            self?.take(point, accuracy: accuracy, at: time)
        }
    }

    /// Saves a recovered draft as a finished hike without starting GPS again.
    @discardableResult
    public func finishRecoveredRecording() async -> Hike? {
        guard let draft = recoverableRecording, let log else { return nil }
        recoverableRecording = nil
        await draftSaveTask?.value
        let segments = draft.kept.map { GeoLine.thinned($0, spacing: TrackBuilder.spacing) }
        guard !segments.isEmpty else {
            try? await log.clearDraft()
            notice = "That hike was too short to keep"
            return nil
        }
        let finishedAt = draft.updatedAt
        var hike = Hike(
            title: draft.title, startedAt: draft.startedAt, endedAt: finishedAt, seconds: draft.movingSeconds,
            segments: segments, trailID: draft.trail?.id, updatedAt: finishedAt
        )
        hike.recordedRoute = hike.routeKey
        hike.scoringDifficulty = SeasonDifficulty(draft.trail?.difficulty ?? Difficulty(metres: hike.metres, climb: hike.climb))
        do {
            try await log.save(hike)
            try? await log.clearDraft()
            guard self.log === log else { return nil }
            hikes.insert(hike, at: 0)
            hikes.sort { $0.startedAt > $1.startedAt }
            onHikesChanged?()
            return hike
        } catch {
            recoverableRecording = draft
            notice = "The hike couldn't be saved on this iPhone"
            return nil
        }
    }

    #if DEBUG
    /// Injects an in-memory recovered recording preview for `-show hiking:recovery` without touching disk.
    public func setDebugRecoverable(_ draft: RecordingDraft?) {
        recoverableRecording = draft
    }
    #endif

    #if DEBUG
    /// Invented trails and a walk in progress, in memory only.
    func setDebug(nearby list: [Trail], recording walk: Recording?, at date: Date) {
        show(list, around: list.first?.lines.first?.first ?? GeoPoint(latitude: 40.63, longitude: -111.72), fetchedAt: date)
        recording = walk
    }

    /// Where Nearby stands, for photographing: its list stays unless it's emptied.
    func setDebugNearby(_ state: NearbyState, emptied: Bool = false) {
        if emptied { nearby = [] }
        nearbyState = state
    }
    #endif

    public func discardRecoveredRecording() {
        recoverableRecording = nil
        dropDraft()
    }

    func flushDraftSave() async {
        scheduleDraftSave()
        await draftSaveTask?.value
    }

    private func scheduleDraftSave(at time: Date? = nil) {
        guard let current = recording, let log else { return }
        let stamp = time ?? now()
        let draft = RecordingDraft(
            startedAt: current.startedAt,
            updatedAt: stamp,
            trail: current.trail,
            segments: current.track.segments,
            movingSeconds: current.track.movingSeconds,
            isPaused: current.track.isPaused,
            includeOnBoards: current.includeOnBoards
        )
        pointsSinceDraftSave = 0
        lastDraftSave = stamp
        let earlier = draftSaveTask
        draftSaveTask = Task { [weak self] in
            await earlier?.value
            do {
                try await log.saveDraft(draft)
                self?.draftSaved(nil)
            } catch {
                self?.draftSaved(error)
            }
        }
    }

    /// A failed save is tried again with the next point; the second in a row is said out loud.
    private func draftSaved(_ error: (any Error)?) {
        guard let error else {
            failedDraftSaves = 0
            saveWarning = nil
            return
        }
        failedDraftSaves += 1
        pointsSinceDraftSave = Self.draftSavePoints
        if failedDraftSaves >= 2 { saveWarning = Self.saveProblem(error) }
    }

    static func saveProblem(_ error: any Error) -> String {
        let code = error as NSError
        let full = (code.domain == NSCocoaErrorDomain && code.code == NSFileWriteOutOfSpaceError)
            || (code.domain == NSPOSIXErrorDomain && code.code == Int(ENOSPC))
        return full ? "Not being saved: storage is full." : "Not being saved: this iPhone couldn't write it."
    }

    private func dropDraft() {
        guard let log else { return }
        let earlier = draftSaveTask
        draftSaveTask = Task {
            await earlier?.value
            try? await log.clearDraft()
        }
    }

    /// Seals the hike and removes the active draft. A recording with no line to it is thrown away instead.
    @discardableResult
    public func finish() async -> Hike? {
        guard let current = recording, let log else { return nil }
        location?.stop()
        recording = nil
        await draftSaveTask?.value
        let segments = current.track.kept.map { GeoLine.thinned($0, spacing: TrackBuilder.spacing) }
        guard !segments.isEmpty else {
            try? await log.clearDraft()
            notice = "That hike was too short to keep"
            return nil
        }
        let finishedAt = now()
        var hike = Hike(
            title: current.title, startedAt: current.startedAt, endedAt: finishedAt, seconds: current.track.movingSeconds,
            segments: segments, trailID: current.trail?.id, updatedAt: finishedAt
        )
        hike.recordedRoute = hike.routeKey
        hike.scoringDifficulty = SeasonDifficulty(current.trail?.difficulty ?? Difficulty(metres: hike.metres, climb: hike.climb))
        hike.boardTime = current.timer?.result(
            hikeMetres: hike.metres, trimMetres: Double(ranked?.trimMetres ?? RankedSettings().trimMetres),
            include: current.includeOnBoards
        )
        do {
            try await log.save(hike)
            try? await log.clearDraft()
            guard self.log === log else { return nil }
            hikes.insert(hike, at: 0)
            onHikesChanged?()
            if hike.boardTime?.status == .waiting { await sendWaitingTimes() }
            return hikes.first { $0.id == hike.id } ?? hike
        } catch {
            // Preserve the walk immediately as a recoverable draft so Start can never overwrite it (GAP-75).
            if !segments.isEmpty {
                let fallback = RecordingDraft(
                    startedAt: current.startedAt,
                    updatedAt: finishedAt,
                    trail: current.trail,
                    segments: current.track.segments,
                    movingSeconds: current.track.movingSeconds,
                    isPaused: true,
                    includeOnBoards: current.includeOnBoards
                )
                recoverableRecording = fallback
                try? await log.saveDraft(fallback)
            }
            notice = "The hike couldn't be saved yet. Your route is still waiting above."
            return nil
        }
    }

    public func discard() {
        location?.stop()
        recording = nil
        dropDraft()
    }

    // MARK: Hikes

    public func rename(_ hike: Hike, to title: String) async {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let index = hikes.firstIndex(where: { $0.id == hike.id }) else { return }
        hikes[index].title = clean
        hikes[index].updatedAt = now()
        try? await log?.save(hikes[index])
    }

    /// Takes the hike off the list at once and deletes it for good after five seconds, unless Undo is pressed.
    public func delete(_ hike: Hike) {
        guard hikes.contains(where: { $0.id == hike.id }) else { return }
        // A delete already waiting goes through now, so only the newest can be undone.
        deleting?.cancel()
        if let earlier = recentlyDeleted, let log {
            Task { try? await log.delete(hike: earlier.id) }
        }
        hikes.removeAll { $0.id == hike.id }
        recentlyDeleted = hike
        undoUntil = Date().addingTimeInterval(Self.undoSeconds)
        onHikesChanged?()
        deleting = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.undoSeconds))
            guard !Task.isCancelled else { return }
            await self?.finishPendingDelete()
        }
    }

    public func undoDelete() {
        deleting?.cancel()
        deleting = nil
        guard let hike = recentlyDeleted else { return }
        recentlyDeleted = nil
        hikes.append(hike)
        hikes.sort { $0.startedAt > $1.startedAt }
        onHikesChanged?()
    }

    func finishPendingDelete() async {
        deleting?.cancel()
        deleting = nil
        guard let hike = recentlyDeleted else { return }
        recentlyDeleted = nil
        try? await log?.delete(hike: hike.id)
    }

    // MARK: Sharing

    /// The draft Social's composer opens with. The route picture leaves off the first and last 200 m.
    public func draft(for hike: Hike, image: Data?) -> PostDraft {
        PostDraft(title: hike.title, body: hike.postBody(units: units), image: image, source: hike.ref)
    }

    /// The route to draw in a shared picture, with its ends trimmed for privacy.
    public static func sharedRoute(of hike: Hike, trim: Double = privacyTrim) -> [[GeoPoint]] {
        let whole = hike.points
        let trimmed = GeoLine.trimmed(whole, by: max(trim, privacyTrim))
        return trimmed.count > 1 ? [trimmed] : []
    }

    public func share(_ hike: Hike, image: Data?) {
        onShare?(draft(for: hike, image: image))
    }

    // MARK: Home tile

    /// The distance walked in the month so far, and how many hikes.
    public func month(at date: Date = Date()) -> (metres: Double, count: Int) {
        let totals = HikeStatistics.monthlyTotals(for: hikes, at: date, calendar: .autoupdatingCurrent)
        return (totals.metres, totals.hikes)
    }

    public var glance: ModuleGlance? {
        guard phase == .ready else { return nil }
        if let recording {
            return ModuleGlance(lines: ["Recording · \(units.distance(recording.track.metres))"])
        }
        if let last = hikes.first {
            let month = month()
            return ModuleGlance(lines: [
                "\(last.title) · \(units.distance(last.metres))",
                "\(units.distance(month.metres)) this month",
            ])
        }
        return ModuleGlance(lines: ["Record a hike or find trails nearby"], isQuiet: true)
    }

    // MARK: Key change

    /// Stops recording and closes the log, so nothing more is written under the old key.
    public func stopForKeyChange() async {
        requestedHike = nil
        onHikesChanged = nil
        cancelImports()
        location?.stop()
        await draftSaveTask?.value
        recording = nil
        recoverableRecording = nil
        await finishPendingDelete()
        await log?.close()
        log = nil
        hikes = []
        allSaved = []
        allGroups = []
        nearby = []
        phase = .failed
    }
}

import Foundation
import Testing
import TotalityCore
@testable import TotalityUI

@Suite("Stage 3 Home & Search")
struct Stage3HomeTests {
    @Test func controlsStayInsideTheirOwnTile() {
        let size = CGSize(width: 320, height: 224)
        let listen = CGRect(x: 180, y: 160, width: 105, height: 44)
        #expect(FixedHomeLayout.containsControl(listen, in: size))
        #expect(!FixedHomeLayout.containsControl(.zero, in: size))
        #expect(!FixedHomeLayout.containsControl(listen, in: .zero))
        #expect(!FixedHomeLayout.containsControl(listen.offsetBy(dx: 0, dy: 224), in: size))
        #expect(!FixedHomeLayout.containsControl(listen.offsetBy(dx: -200, dy: 0), in: size))
    }

    @MainActor @Test func emptySearchKeepsDisclosureWithoutRepeatingPrompt() {
        #expect(SearchView.fieldPrompt == "Search everything")
        #expect(!SearchView.emptyDetail.contains(SearchView.fieldPrompt))
        #expect(SearchView.emptyDetail.contains("Google"))
    }

    @MainActor @Test func readerHoldMenuMatchesApprovedActions() {
        var called: [String] = []
        let actions = HomeTileAction.readerMenu(
            offersListen: true,
            isPlaying: false,
            onListen: { called.append("listen") },
            onOpen: { called.append("open") },
            onAddToTasks: { called.append("tasks") }
        )
        #expect(actions.map(\.title) == ["Listen", "Open", "Add to Tasks"])
        #expect(actions.map(\.systemImage) == ["play.fill", "book", "checklist"])
        for action in actions { action.action() }
        #expect(called == ["listen", "open", "tasks"])

        let paused = HomeTileAction.readerMenu(
            offersListen: true,
            isPlaying: true,
            onListen: {},
            onOpen: {},
            onAddToTasks: {}
        )
        #expect(paused.map(\.title) == ["Pause", "Open", "Add to Tasks"])
        #expect(paused.map(\.systemImage) == ["pause.fill", "book", "checklist"])

        let noListen = HomeTileAction.readerMenu(
            offersListen: false,
            isPlaying: false,
            onListen: {},
            onOpen: {},
            onAddToTasks: {}
        )
        #expect(noListen.map(\.title) == ["Open", "Add to Tasks"])
    }

    @MainActor @Test("All eleven HOME-07 hold menus keep the approved actions, order, and working callbacks")
    func allElevenHoldMenusMatchMockup() {
        var fired: [String] = []
        let cases: [(String, [HomeTileAction], [String], [String])] = [
            ("reader", HomeTileAction.readerMenu(
                offersListen: true, isPlaying: false,
                onListen: { fired.append("reader.listen") },
                onOpen: { fired.append("reader.open") },
                onAddToTasks: { fired.append("reader.tasks") }
            ), ["Listen", "Open", "Add to Tasks"], ["reader.listen", "reader.open", "reader.tasks"]),
            ("messages", HomeTileAction.messagesMenu(
                onNewMessage: { fired.append("messages.new") },
                onMarkAllRead: { fired.append("messages.read") },
                onSearch: { fired.append("messages.search") }
            ), ["New message", "Mark all read", "Search"], ["messages.new", "messages.read", "messages.search"]),
            ("calendar", HomeTileAction.calendarMenu(
                onNewEvent: { fired.append("calendar.new") },
                onToday: { fired.append("calendar.today") }
            ), ["New event", "Today"], ["calendar.new", "calendar.today"]),
            ("tasks", HomeTileAction.tasksMenu(
                onAddTask: { fired.append("tasks.add") },
                onUpcoming: { fired.append("tasks.upcoming") }
            ), ["Add a task", "Upcoming"], ["tasks.add", "tasks.upcoming"]),
            ("mail", HomeTileAction.mailMenu(
                hasUnread: true,
                onWrite: { fired.append("mail.write") },
                onMarkAllRead: { fired.append("mail.read") }
            ), ["Write", "Mark all read"], ["mail.write", "mail.read"]),
            ("photos", HomeTileAction.photosMenu(
                onAddPhotos: { fired.append("photos.add") },
                onAlbums: { fired.append("photos.albums") }
            ), ["Add photos", "Albums"], ["photos.add", "photos.albums"]),
            ("people", HomeTileAction.peopleMenu(
                callName: "Leo",
                onAddPerson: { fired.append("people.add") },
                onSecondary: { fired.append("people.call") }
            ), ["Add a person", "Call Leo"], ["people.add", "people.call"]),
            ("health", HomeTileAction.healthMenu(
                onAddFood: { fired.append("health.food") },
                onWorkout: { fired.append("health.workout") }
            ), ["Add food", "Start a workout"], ["health.food", "health.workout"]),
            ("music", HomeTileAction.musicMenu(
                onPlay: { fired.append("music.play") },
                onLiked: { fired.append("music.liked") },
                onUpNext: { fired.append("music.next") }
            ), ["Play", "Liked", "Up next"], ["music.play", "music.liked", "music.next"]),
            ("news", HomeTileAction.newsMenu(
                onSaved: { fired.append("news.saved") },
                onSearch: { fired.append("news.search") }
            ), ["Saved", "Search"], ["news.saved", "news.search"]),
            ("clock", HomeTileAction.clockMenu(
                onNewAlarm: { fired.append("clock.alarm") },
                onNewTimer: { fired.append("clock.timer") }
            ), ["New alarm", "New timer"], ["clock.alarm", "clock.timer"]),
        ]

        for (tile, actions, expectedTitles, expectedFired) in cases {
            fired.removeAll()
            #expect(actions.map(\.title) == expectedTitles, "Wrong titles for \(tile)")
            for action in actions { action.action() }
            #expect(fired == expectedFired, "Wrong callbacks for \(tile)")
        }
    }

    @Test("Saved Home snapshot fallback covers all eleven data modules including Weather, Hiking, Health, Music, News, and Clock")
    func savedSnapshotFallbackCoversAllModules() {
        let covered: [ModuleID] = [.reader, .messages, .calendar, .tasks, .mail, .weather, .hiking, .health, .player, .news, .clock]
        for module in covered {
            #expect(FixedHomeLayout.acceptsSavedSnapshot(module), "Missing saved fallback for \(module.rawValue)")
        }
        let comma = SavedCalendarHomeTile.parseFirstLine("Dentist, 10:41 AM")
        #expect(comma.title == "Dentist")
        #expect(comma.time == "10:41 AM")
        let dot = SavedCalendarHomeTile.parseFirstLine("Standup · 9:00 AM")
        #expect(dot.title == "Standup")
        #expect(dot.time == "9:00 AM")
    }

    @MainActor @Test func accountLabelsOptIntoSentenceCase() {
        #expect(SectionLabel("Recovery key", sentenceCase: true).sentenceCase)
        #expect(!SectionLabel("Library").sentenceCase)
    }

    @MainActor
    @Test("An unchanged Home ends the pull immediately")
    func refreshEndsWithWork() async {
        var calls = 0
        let start = ContinuousClock.now
        await HomeRefresh.run(limit: .seconds(3)) { calls += 1 }
        let elapsed = start.duration(to: .now)
        #expect(calls == 1)
        #expect(elapsed < .seconds(1))
    }

    @MainActor
    @Test("The spinner deadline leaves an in-flight Home refresh running")
    func slowRefreshContinues() async {
        let gate = AsyncStream<Void>.makeStream()
        let completion = AsyncStream<Bool>.makeStream()
        await HomeRefresh.run(limit: .zero) {
            for await _ in gate.stream {}
            completion.continuation.yield(!Task.isCancelled)
            completion.continuation.finish()
        }
        gate.continuation.finish()
        var iterator = completion.stream.makeAsyncIterator()
        let completed = await iterator.next()
        #expect(completed == true)
    }

    #if DEBUG
    @Test func namedHomeSections() {
        let names = ["today", "friends", "outside", "anytime"]
        #expect(names.compactMap { FixedHomeLayout.scrollSection(named: $0)?.scrollID }
            == ["home.section.Today", "home.section.Friends", "home.section.Outside", "home.section.Anytime"])
        #expect(FixedHomeLayout.scrollSection(named: "bottom") == nil)
    }
    #endif

    @MainActor
    @Test("Every Home menu action reaches its own module once, including after a cold open")
    func shortcutDestinations() throws {
        let routes: [(HomeShortcut, ModuleID, String, String)] = [
            (.addReading, .reader, "Add a book or file", "Reader"),
            (.newMessage, .messages, "New message", "Messages"),
            (.searchMessages, .messages, "Search", "Messages"),
            (.newEvent, .calendar, "New event", "Calendar"),
            (.upcoming, .tasks, "Upcoming", "Tasks"),
            (.write, .mail, "Write", "Mail"),
            (.addPhotos, .photos, "Add photos", "Photos"),
            (.albums, .photos, "Albums", "Photos"),
            (.addPerson, .contacts, "Add a person", "Contacts"),
            (.addPlace, .weather, "Add a place", "Weather"),
            (.findTrails, .hiking, "Find trails", "Hiking"),
            (.recordHike, .hiking, "Record hike", "Hiking"),
            (.addFood, .health, "Add food", "Health"),
            (.workout, .health, "Start a workout", "Health"),
            (.savedNews, .news, "Saved", "News"),
            (.searchNews, .news, "Search", "News"),
            (.newAlarm, .clock, "New alarm", "Clock"),
            (.newTimer, .clock, "New timer", "Clock"),
            (.liked, .player, "Liked", "Music"),
            (.upNext, .player, "Up next", "Music"),
        ]
        #expect(Set(routes.map { $0.0 }) == Set(HomeShortcut.allCases))
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let app = try String(contentsOf: root.appendingPathComponent("App/Totality/RootView.swift"), encoding: .utf8)
        #expect(app.contains("onNewMessage: { openHomeShortcut(.newMessage) }"))
        #expect(app.contains(".environment(\\.homeLaunch, homeLaunch)"))
        for (shortcut, module, title, package) in routes {
            var destination: HomeLaunch?
            let button = shortcut.action { destination = HomeLaunch($0) }
            #expect(button.title == title)
            button.action()
            let launch = try #require(destination)
            #expect(launch.pending?.module == module)
            #expect(!launch.take(shortcut, ready: false))
            let other: HomeShortcut = shortcut == .albums ? .addPhotos : .albums
            #expect(!launch.take(other, ready: true))
            #expect(launch.take(shortcut, ready: true))
            #expect(!launch.take(shortcut, ready: true))

            let folder = package == "News" ? "" : "Views/"
            let view = shortcut == .addReading ? "ReaderFolderView" : "\(package)HomeView"
            let file = "Sources/Totality\(package)/\(folder)\(view).swift"
            let screen = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            if shortcut == .addReading {
                // Approved `m-tile-light.jpg` puts Listen, Open, and Add to Tasks in the hold menu;
                // Add reading stays wired to the empty Reader tile button.
                #expect(app.contains("onAddReading: { openHomeShortcut(.addReading) }"))
                #expect(app.contains("HomeTileAction.readerMenu("))
            } else {
                #expect(
                    app.contains("openHomeShortcut(.\(shortcut))")
                        || app.contains("HomeShortcut.\(shortcut).action(open: openHomeShortcut)")
                )
            }
            #expect(screen.contains(".onHomeShortcut(.\(shortcut)"))
        }
    }

    @Test("Fixed Home matches approved order without Web, Ask, or Groups tiles")
    func fixedHomeOrder() {
        #expect(FixedHomeLayout.hero == .reader)
        #expect(FixedHomeLayout.sections.map(\.title) == ["Today", "Friends", "Outside", "Anytime"])
        #expect(FixedHomeLayout.allModules == [
            .reader,
            .messages, .calendar, .tasks, .mail,
            .social, .photos, .contacts,
            .weather, .hiking, .health,
            .player, .news, .clock,
        ])
        #expect(!FixedHomeLayout.allModules.contains(.web))
        #expect(!FixedHomeLayout.allModules.contains(.ai))
        #expect(!FixedHomeLayout.allModules.contains(.groups))
        #expect(Set(FixedHomeLayout.allModules).count == FixedHomeLayout.allModules.count)
    }

    @MainActor
    @Test("A legacy hidden list and custom order cannot hide or reorder fixed tiles")
    func ignoresOldHomeChoices() {
        let home = HomeView(modules: Array(ModuleEntry.all.reversed()),
                            removed: Set(FixedHomeLayout.allModules), onOpen: { _ in })
        #expect(home.modules.map(\.id) == FixedHomeLayout.allModules)
    }

    @Test("AppUnits mirrors into Weather and Health defaults")
    func appUnitsMirrorsAcrossModules() throws {
        let suite = "stage3-units-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let units = AppUnits(distance: .kilometers, temperature: .celsius, weight: .kg, wind: .kmh)
        units.store(in: defaults)

        #expect(AppUnits.stored(in: defaults) == units)
        #expect(units.summary == "Kilometers, °C")

        let weatherData = try #require(defaults.data(forKey: AppUnits.weatherDefaultsKey))
        let weatherJSON = try JSONDecoder().decode([String: String].self, from: weatherData)
        #expect(weatherJSON["temperature"] == "celsius")
        #expect(weatherJSON["speed"] == "kmh")

        let healthData = try #require(defaults.data(forKey: AppUnits.healthDefaultsKey))
        let healthJSON = try JSONDecoder().decode([String: String].self, from: healthData)
        #expect(healthJSON["mass"] == "kg")
        #expect(units.fullSummary == "Kilometers, °C, kg, km/h")
        defaults.set(try JSONEncoder().encode(["mass": "lb", "energy": "kJ", "length": "cm"]), forKey: AppUnits.healthDefaultsKey)
        var updated = AppUnits.stored(in: defaults)
        #expect(updated.weight == .lb)
        updated.wind = .mph
        updated.store(in: defaults)
        let saved = try #require(defaults.data(forKey: AppUnits.healthDefaultsKey))
        #expect(try JSONDecoder().decode([String: String].self, from: saved) == ["mass": "lb", "energy": "kJ", "length": "cm"])
        #expect(AppUnits.stored(in: defaults).fullSummary == "Kilometers, °C, lb, mph")
    }

    @MainActor
    @Test("SearchModel keeps query, results, and scroll place until reset")
    func searchPreservesWordsAndScrollPlace() async {
        struct StubSearcher: ModuleSearcher {
            let module: ModuleID = .reader
            let kinds: Set<ContentKind> = []
            func search(_ query: String) async throws -> [SearchHit] {
                [SearchHit(module: .reader, itemID: "doc-1", title: "Permit \(query)")]
            }
        }
        let search = UniversalSearch(searchers: [StubSearcher()])
        let model = SearchModel(search: search, pause: .zero)
        model.query = "uintas"
        for _ in 0..<400 where model.phase != .finished {
            try? await Task.sleep(for: .milliseconds(5))
        }

        #expect(model.query == "uintas")
        #expect(model.results.groups.first?.hits.first?.title == "Permit uintas")
        model.lastScrollID = "reader:doc-1"
        #expect(model.lastScrollID == "reader:doc-1")

        model.reset()
        #expect(model.query.isEmpty)
        #expect(model.results.groups.isEmpty)
        #expect(model.lastScrollID == nil)
    }

    @MainActor
    @Test("HomePillBar keeps frosted rules with 5-icon bar")
    func pillBarFrosted() {
        #expect(HomePillBar.isFrosted(offset: 0, previous: 120, wasFrosted: false))
        #expect(!HomePillBar.isFrosted(offset: 200, previous: 100, wasFrosted: true))
    }

    @Test("Saved Home snapshot glances stay distinct from quiet/empty states (HOME-17)")
    func savedGlanceIsNotQuietOrEmpty() {
        let ref = ContentRef(
            module: .reader, kind: .file, id: UUID(),
            keyRef: .crk(objectID: UUID()), preview: ContentRef.Preview(title: "Kiln schedule")
        )
        let hero = GlanceHero(itemID: UUID(), title: "Kiln schedule", detail: "Page 5 of 12", progress: 5.0 / 12.0)
        let saved = ModuleGlance(lines: ["Kiln schedule", "Page 5 of 12"], isQuiet: false, isSaved: true, reference: ref, hero: hero)
        let empty = ModuleGlance(lines: ["No items"], isQuiet: true)
        #expect(saved.isSaved)
        #expect(!saved.isQuiet)
        #expect(saved.reference == ref)
        #expect(saved.hero == hero)
        #expect(saved.lines == ["Kiln schedule", "Page 5 of 12"])
        #expect(!empty.isSaved)
        #expect(empty.isQuiet)
    }

    @MainActor
    @Test("Storage breakdown uses cloud quotas only and never mixes local folder sizes (ACC-11)")
    func storageBreakdownOrder() async throws {
        let suite = "stage3-storage-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = StorageModel(
            sources: StorageModel.Sources(
                account: { "u1" },
                sealed: { StorageQuota(used: 1_200, limit: 2_000) },
                mailbox: { StorageQuota(used: 300, limit: 1_000) },
                parts: { _ in [StoragePart(name: "Photos", bytes: 9_000), StoragePart(name: "Reader", bytes: 4_000)] }
            ),
            defaults: defaults
        )
        await model.refresh()
        let parts = StorageSection.breakdown(for: model)
        #expect(parts.map(\.name) == ["Photos, Reader & Music", "Mail"])
        #expect(parts[0].bytes == 1_200)
        #expect(parts[1].bytes == 300)
        #expect(parts.reduce(0) { $0 + $1.bytes } == model.combinedQuota?.used)
    }

    @MainActor
    @Test("Search filter pills restrict results to the chosen module without rewriting query")
    func searchFilterRestrictsModule() {
        let results = SearchResults(groups: [
            SearchResults.Group(module: .mail, hits: [SearchHit(module: .mail, itemID: "1", title: "Permit")]),
            SearchResults.Group(module: .reader, hits: [SearchHit(module: .reader, itemID: "2", title: "Permit PDF")]),
        ])
        let mailOnly = SearchView.filteringResults(results, by: .mail)
        #expect(mailOnly.groups.map(\.module) == [.mail])
        let all = SearchView.filteringResults(results, by: nil)
        #expect(all.groups.count == 2)
    }

    @Test("Saved glance lineTargets preserve exact row destinations across tasks, calendar, messages, and mail")
    func savedGlanceLineTargetsRoundTrip() throws {
        let taskID = UUID().uuidString
        let target = NotificationTarget(module: .tasks, kind: "task", item: taskID).owned(by: "owner-1")
        let glance = ModuleGlance(lines: ["Water plants", "1 overdue"], isQuiet: false, isSaved: true, lineTargets: [target, nil])
        let encoded = try JSONEncoder().encode(glance.lineTargets)
        let decoded = try JSONDecoder().decode([NotificationTarget?].self, from: encoded)
        #expect(decoded == [target, nil])
        #expect(decoded[0]?.item == taskID)
        #expect(decoded[0]?.owner == "owner-1")
    }

    @MainActor
    @Test("Saved owned Home target survives same-account reset while ownerless target is rejected")
    func savedTargetSurvivesResetAfterReactivation() async {
        let router = AlertRouter()
        router.activate(owner: "owner-1")
        router.reset(keepForOwner: "owner-1")

        let ownerless = NotificationTarget(module: .tasks, kind: "task", item: UUID().uuidString)
        _ = router.request(ownerless)
        #expect(router.current == nil)

        let owned = ownerless.owned(by: "owner-1")
        _ = router.request(owned)
        #expect(router.current?.target == owned)

        router.activate(owner: "owner-1")
        #expect(router.current?.target == owned)
    }
}

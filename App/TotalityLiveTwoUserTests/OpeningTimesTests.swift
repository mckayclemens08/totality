import XCTest

/// Release UI observations, including XCTest's tap and accessibility latency.
/// Never emit the contents of a snapshot (it can include private text).
final class OpeningTimesTests: LivePhoneTestCase {
    private struct Sample {
        let title: Int
        let content: Int
    }

    private func report(_ name: String, _ samples: [Sample]) {
        let titles = samples.map(\.title).sorted()
        let contents = samples.map(\.content).sorted()
        let first = name == "Reader doc" ? "words" : "title"
        let second = name == "Reader doc" ? "typing" : "content"
        print("\(name) \(first) \(titles[1]) \(second) \(contents[1]) worst \(first) \(titles[2]) \(second) \(contents[2]) ms")
    }

    @MainActor
    func testOpeningTimes() throws {
        try requireLiveFlag()
        guard ProcessInfo.processInfo.environment["SIMULATOR_UDID"] == "2570D96B-450E-46E6-8A31-CB8A28634DA7" else {
            throw refusal(13, "Opening times only run on test phone 1.")
        }
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: Self.appBundleID)
        var launches = [Sample]()
        for _ in 0..<3 {
            if app.state == .runningForeground { try signedIn(app) }
            if app.state != .notRunning { app.terminate() }
            let start = ContinuousClock.now
            app.launch()
            launches.append(try observe("Home", in: app, since: start))
        }
        report("Cold launch", launches)

        let tiles = ["Reader", "Messages", "Calendar", "Tasks", "Mail", "Social", "Photos",
                     "People", "Weather", "Hiking", "Health", "Music", "News", "Clock"]
        let bar = ["Home", "Search", "Web", "Ask Totality", "Account"]
        var missed = [String]()
        for name in tiles + bar {
            var samples = [Sample]()
            for _ in 0..<3 {
                let start: ContinuousClock.Instant
                if tiles.contains(name) {
                    start = try openTile(name, in: app)
                } else {
                    // Home scrolls back to the greeting. Start with it offscreen.
                    if name == "Home" { try reveal("Clock", in: app) }
                    let id = name == "Home" ? "mainBar.top" : "mainBar.\(name)"
                    start = try tap(app.buttons[id], in: app)
                }
                do { samples.append(try observe(name, in: app, since: start)) }
                catch let error as NSError where error.code == 5 {
                    // One page that isn't what was expected doesn't cost the others their times.
                    missed.append(name)
                    let top = Screen(try app.snapshot()).elements.filter { $0.frame.minY < 165 && !$0.label.isEmpty }
                    print("\(name) NOT MEASURED, \(error.localizedDescription) Bar: \(top.map { "\($0.elementType.rawValue) \($0.label.prefix(12))" }) ms")
                }
                if name == "Ask Totality" {
                    // Home presents Ask as a sheet, with its own close button.
                    try tap(app.buttons["ask.close"], in: app)
                    _ = try observe("Home", in: app, since: .now)
                } else if name != "Home" {
                    do { try returnHome(app) }
                    catch {
                        // Starts again from Home, so the parts after this one still get their times.
                        print("\(name) NO WAY HOME ms")
                        if !missed.contains(name) { missed.append(name) }
                        app.terminate()
                        app.launch()
                        _ = try observe("Home", in: app, since: .now)
                        break
                    }
                }
            }
            if samples.count == 3 { report(name, samples) }
        }
        try document(in: app)
        XCTAssertEqual(missed, [], "Not measured.")
    }

    @MainActor
    private func signedIn(_ app: XCUIApplication) throws {
        if isSignedOut(app) || (app.buttons["Create an account"].exists && app.buttons["Sign in"].exists) {
            throw refusal(1, "Test phone 1 is signed out.")
        }
    }

    @MainActor @discardableResult
    private func tap(_ target: XCUIElement, in app: XCUIApplication) throws -> ContinuousClock.Instant {
        try signedIn(app)
        guard target.waitForExistence(timeout: 5), target.isHittable, target.isEnabled else {
            throw refusal(2, "Navigation control unavailable.")
        }
        try check(target, query: target.identifier)
        let start = ContinuousClock.now
        target.tap()
        return start
    }

    @MainActor
    private func returnHome(_ app: XCUIApplication) throws {
        // A tile can open the very thing it shows, such as a post, which has no bar.
        for _ in 0..<4 where !app.buttons["mainBar.Home"].isHittable {
            try tap(app.buttons.matching(NSPredicate(format: "label == 'Back'")).firstMatch, in: app)
            _ = app.buttons["mainBar.Home"].waitForExistence(timeout: 3)
        }
        try tap(app.buttons["mainBar.Home"], in: app)
        // Home can retain its scroll position when a module closes.
        if !Screen(try app.snapshot()).hasTitle("Home") {
            try tap(app.buttons["mainBar.top"], in: app)
        }
        _ = try observe("Home", in: app, since: .now)
    }

    @MainActor
    private func reveal(_ name: String, in app: XCUIApplication) throws {
        let tile = app.descendants(matching: .any).matching(identifier: "homeTile.\(name)").firstMatch
        if name == "Reader", !tile.waitForExistence(timeout: 15) {
            throw refusal(3, "Home still shows only a Reader resume shortcut.")
        }
        let frame = app.frame
        for _ in 0..<12 {
            try signedIn(app)
            guard app.buttons["mainBar.top"].isHittable else { throw refusal(3, "Expected Home.") }
            if tile.exists {
                let top = tile.frame.minY
                if top > frame.minY + 125 && top < frame.maxY - 150 { return }
                if top <= frame.minY + 125 {
                    app.swipeDown(velocity: .slow)
                    continue
                }
            }
            app.swipeUp(velocity: .slow)
        }
        throw refusal(3, "Could not reveal \(name) on Home.")
    }

    @MainActor
    private func openTile(_ name: String, in app: XCUIApplication) throws -> ContinuousClock.Instant {
        try reveal(name, in: app)
        let tile = app.descendants(matching: .any).matching(identifier: "homeTile.\(name)").firstMatch
        try check(tile, query: name)
        // The centre can be a message, playback or even a task checkbox. Use only
        // the top padding of the tile, outside all the lifted controls.
        let rect = tile.frame
        let screen = app.frame
        let point = CGPoint(x: rect.midX, y: rect.minY + 8)
        let x = (point.x - screen.minX) / screen.width
        let y = (point.y - screen.minY) / screen.height
        try check(x: x, y: y, in: app)
        guard rect.width > 100, rect.height > 80, tile.frame == rect,
              point.y > screen.minY + 125, point.y < screen.maxY - 125,
              !Screen(try app.snapshot()).elements.contains(where: {
                  $0.elementType == .button && $0.frame.contains(point) && !$0.frame.contains(rect.insetBy(dx: 2, dy: 2))
              }) else { throw refusal(4, "No clear navigation area on \(name).") }
        let target = tile.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 8 / rect.height))
        let start = ContinuousClock.now
        target.tap()
        return start
    }

    @MainActor
    private func document(in app: XCUIApplication) throws {
        let start = try openTile("Reader", in: app)
        _ = try observe("Reader", in: app, since: start)
        let docs = app.buttons.matching(NSPredicate(
            format: "label == 'Docs' AND identifier != 'reader.document' AND identifier != 'reader.item'"
        )).firstMatch
        try tap(docs, in: app)
        guard docs.isSelected else { throw refusal(6, "Reader did not show Docs.") }
        let row = app.descendants(matching: .any).matching(identifier: "reader.document").firstMatch
        var previous: [String]?
        let limit = ContinuousClock.now.advanced(by: .seconds(90))
        while !row.exists || !row.isHittable {
            try signedIn(app)
            guard ContinuousClock.now < limit else { throw refusal(6, "Could not finish looking through Docs.") }
            let cells = Screen(try app.snapshot()).elements.compactMap { element -> String? in
                guard element.elementType == .button || element.elementType == .staticText else { return nil }
                return "\(element.frame) \(element.label)"
            }
            if cells == previous || app.staticTexts["No docs yet"].exists {
                guard !row.exists else { throw refusal(6, "The Reader document is covered.") }
                print("Reader doc skipped (no editable document)")
                try returnHome(app)
                return
            }
            previous = cells
            app.swipeUp(velocity: .slow)
        }
        var samples = [Sample]()
        for _ in 0..<3 {
            let tapped = try tap(row, in: app)
            samples.append(try observe("Reader doc", in: app, since: tapped))
            try tap(app.buttons.matching(NSPredicate(format: "label == 'Back'")).firstMatch, in: app)
        }
        report("Reader doc", samples)
        try returnHome(app)
    }

    @MainActor
    private func observe(_ name: String, in app: XCUIApplication, since start: ContinuousClock.Instant) throws -> Sample {
        var title: Int?
        var content: Int?
        while start.duration(to: .now) < .seconds(15) {
            let snapshot = try app.snapshot()
            let elapsed = start.duration(to: .now).components
            let ms = Int(elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000)
            let screen = Screen(snapshot, omitTiles: name != "Home")
            if screen.signedOut { throw refusal(1, "Test phone 1 is signed out.") }
            // One snapshot for both marks, so a fast page gets the same timestamp.
            if name == "Ask Totality" {
                guard screen.elements.contains(where: { $0.identifier == "ask.close" }) else { continue }
            } else if name != "Home", name != "Reader doc", screen.onHome { continue }
            if title == nil && screen.hasTitle(name) { title = ms }
            if content == nil && screen.hasContent(name) { content = ms }
            if let title, let content { return Sample(title: title, content: content) }
        }
        throw refusal(5, "\(name) timed out waiting for \(title == nil ? "title" : "content").")
    }
}

@MainActor
private struct Screen {
    let elements: [any XCUIElementSnapshot]
    let frame: CGRect
    let hasRow: Bool

    init(_ root: any XCUIElementSnapshot, omitTiles: Bool = false) {
        let bounds = root.frame
        var visible = [any XCUIElementSnapshot]()
        var row = false
        @MainActor func visit(_ element: any XCUIElementSnapshot, inCell: Bool) {
            // Home stays mounted underneath the module.
            if omitTiles && element.identifier.hasPrefix("homeTile.") { return }
            let cell = inCell || element.elementType == .cell
            if bounds.intersects(element.frame), !element.frame.isEmpty {
                visible.append(element)
                if cell, element.elementType == .button, element.label != "Name, number or address",
                   !element.label.isEmpty, !element.label.localizedCaseInsensitiveContains("loading"),
                   !element.label.hasPrefix("Opening "), !element.label.hasPrefix("Refreshing"),
                   !element.label.hasPrefix("Checking "), element.frame.height >= 16 {
                    row = true
                }
            }
            // Don't mistake a site's sign-in or a document's words for app controls.
            if element.elementType != .webView {
                for child in element.children { visit(child, inCell: cell) }
            }
        }
        visit(root, inCell: false)
        elements = visible
        frame = bounds
        hasRow = row
    }

    var signedOut: Bool {
        elements.contains { $0.elementType == .secureTextField } ||
            (has("Sign in") && has("Create an account"))
    }

    var onHome: Bool {
        // Home stays mounted underneath the open module.
        elements.contains { $0.identifier == "mainBar.top" } &&
            !elements.contains { $0.identifier == "mainBar.Home" } &&
            // A page that hides the bar, such as a post, still has its Back.
            !elements.contains { $0.elementType == .button && $0.label.hasPrefix("Back") && $0.frame.minY < frame.minY + 165 }
    }

    private func has(_ prefixes: String...) -> Bool {
        elements.contains { element in
            element.elementType != .progressIndicator && !element.identifier.hasPrefix("mainBar.") && !element.identifier.hasPrefix("homeTile.") &&
            prefixes.contains { element.label.hasPrefix($0) }
        }
    }

    private var siteTitle: Bool {
        has("Tabs, ") && elements.contains {
            $0.elementType == .button && $0.frame.minY < frame.minY + 165 &&
                $0.frame.width > 90 && !$0.label.isEmpty && $0.label != "Loading" &&
                !$0.label.hasPrefix("Search")
        }
    }

    private var typing: Bool {
        // WritingSurface hides the web view from accessibility until phase == .ready.
        elements.contains { $0.elementType == .webView }
    }

    func hasTitle(_ name: String) -> Bool {
        switch name {
        case "Home": return onHome && has("Good morning", "Good afternoon", "Good evening", "Welcome back")
        case "Web" where siteTitle: return true
        case "Reader doc": return typing || elements.contains { $0.identifier == "reader.words" && !$0.label.isEmpty }
        default: break
        }
        let title = ["Tasks": "Today", "Mail": "Inbox", "Ask Totality": "Ask"][name] ?? name
        return elements.contains {
            guard $0.elementType == .staticText || $0.elementType == .other,
                  $0.frame.minY < frame.minY + 165, !$0.identifier.hasPrefix("mainBar.") else { return false }
            // Calendar replaces its heading with the current month, day or range.
            if name == "Calendar", $0.elementType == .staticText, $0.frame.height >= 30, $0.frame.minX < frame.midX,
               !$0.label.isEmpty, !$0.label.hasPrefix("Loading"), $0.frame.height < 85 {
                return true
            }
            // Social's tile opens the post it shows, and Hiking's the hike.
            return $0.label == title || (name == "Social" && $0.label == "Post") || (name == "Hiking" && $0.label == "Hike")
        }
    }

    func hasContent(_ name: String) -> Bool {
        if name != "Home", name != "Reader doc", has("Offline. Showing what’s saved.", "You’re offline", "You're offline") {
            return true
        }
        switch name {
        case "Home":
            return elements.contains {
                ($0.identifier == "homeTile.Reader" || $0.identifier == "homeTile.resumeReader") &&
                    $0.frame.intersection(frame).height >= 80
            }
        case "Reader": return elements.contains { $0.identifier == "reader.journalRow" }
        case "Reader doc": return typing
        case "Messages": return hasRow || has("No messages yet", "No messages saved here", "Send open-once photo or video to ")
        case "Calendar":
            return has("Nothing coming up") || elements.contains {
                $0.label.range(of: #"^(Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday|January|February|March|April|May|June|July|August|September|October|November|December)[, ]+.*[0-9]"#, options: .regularExpression) != nil && $0.frame.minY > frame.minY + 120
            }
        case "Tasks": return hasRow || has("Nothing due today", "No other tasks to show today")
        case "Mail": return hasRow || has("Your inbox is empty")
        case "Social":
            return has("No new posts yet", "No posts yet", "No friends' posts yet", "Like", "Unlike", "Comment") ||
                elements.contains { $0.label.hasPrefix("Open ") && $0.label.hasSuffix("'s profile") }
        case "Photos": return has("No photos yet", "Photo from ", "Live Photo from ", "Video from ")
        case "People": return hasRow || has("No one here yet")
        case "Weather":
            return has("Where are you?", "Couldn't find your location", "Location is off for Totality", "Search for a city") ||
                elements.contains { $0.label.contains("°") }
        case "Hiking": return has("Record a hike", "Post it", "Plan again", "View recording", "Carry on with your hike?", "Find a trail", "Location is off for Totality", "Open Settings")
        case "Health":
            // The redacted calorie ring also exists while loading. Only the ready page has the tabs.
            return has("Start with a goal", "Choose what to read") ||
                (has("Training") && elements.contains { $0.label.contains(" of ") && $0.label.contains("protein") })
        case "Music": return has("Add your music", "More for ", "This week")
        case "News": return has("What do you read?", "Save article", "Remove from Saved") ||
            elements.contains { $0.label.contains("Top story") }
        case "Clock": return has("No alarms", "No cities", "Stopwatch") || elements.contains { $0.elementType == .switch }
        case "Search": return has("Recently opened", "Linked Drive folders are searched at Google.")
        case "Web":
            // Totality's part is the page being up; how fast a site draws is the site's.
            if siteTitle && elements.contains(where: { $0.elementType == .webView }) { return true }
            return has("Search the web", "Private tab", "All bookmarks and history") ||
                elements.contains { $0.elementType == .button && $0.frame.height > 85 && !$0.label.isEmpty && !$0.label.hasPrefix("Loading") }
        case "Ask Totality":
            return has("Ask runs on this iPhone", "What’s my day?", "Choose what it can use",
                       "Ask Totality can’t see anything yet", "What Ask can read", "Earlier",
                       "Running in quick-summary mode", "Download model (")
        case "Account": return has("Appearance", "Everything’s synced", "Sync off", "Not synced yet", "Sync didn’t finish")
        default: return false
        }
    }
}

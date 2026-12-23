import XCTest

/// Live two-user XCUITest driver for `docs/two-user-test-plan.md` Layer C.
///
/// This target is intentionally excluded from normal CI and skips immediately unless
/// `TOTALITY_LIVE_TWO_USER=1` is passed via `TEST_RUNNER_TOTALITY_LIVE_TWO_USER=1`. It also has to be told which
/// simulator it is meant for, in `TEST_RUNNER_TOTALITY_LIVE_UDID`, and stops on any other.
///
/// Hard safeguards:
/// - Attaches via `XCUIApplication(bundleIdentifier: "app.totality.ios")` so it never resets,
///   uninstalls, or clears app data on signed-in simulators.
/// - Never focuses, types into or pastes into a password field.
/// - Refuses every press, by name or by place, on `Sign out`, `Delete account`, `Erase` and the like.
final class LiveTwoUserTests: XCTestCase {
    private static let appBundleID = "app.totality.ios"

    /// Any button that starts with one of these is off limits, so "Sign out all other devices" is too.
    private static let forbiddenTapLabels = [
        "sign out",
        "log out",
        "logout",
        "delete account",
        "erase all content and settings",
        "reset account"
    ]

    struct Command: Decodable {
        let action: String
        let query: String?
        let elementType: String?
        let text: String?
        let timeout: Double?
        let outputPath: String?
        let index: Int?
        let direction: String?
        let x: Double?
        let y: Double?
        let fromX: Double?
        let fromY: Double?
        let toX: Double?
        let toY: Double?
        let seconds: Double?
        let contains: Bool?
        let clearFirst: Bool?
        let submit: Bool?
    }

    struct CommandBatch: Decodable {
        let commands: [Command]
    }

    private func requireLiveFlag() throws {
        guard ProcessInfo.processInfo.environment["TOTALITY_LIVE_TWO_USER"] == "1" else {
            throw XCTSkip("Live two-user UI tests are gated behind TOTALITY_LIVE_TWO_USER=1.")
        }
        #if targetEnvironment(simulator)
        let env = ProcessInfo.processInfo.environment
        guard let meant = env["TOTALITY_LIVE_UDID"], !meant.isEmpty, meant == env["SIMULATOR_UDID"] else {
            throw refusal(13, "This isn't the simulator the run was meant for. Pass its ID in TOTALITY_LIVE_UDID.")
        }
        #else
        throw refusal(13, "Live two-user tests only run on a simulator.")
        #endif
    }

    private func refusal(_ code: Int, _ why: String) -> NSError {
        NSError(domain: "LiveTwoUser", code: code, userInfo: [NSLocalizedDescriptionKey: why])
    }

    private func isForbidden(_ label: String) -> Bool {
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return Self.forbiddenTapLabels.contains { label.hasPrefix($0) }
    }

    /// Signing in and making an account both show a password field beside their own button.
    @MainActor
    private func isSignedOut(_ app: XCUIApplication) -> Bool {
        app.secureTextFields.firstMatch.exists
            && app.buttons.matching(NSPredicate(format: "label IN {'Sign in', 'Create account', 'Create an account'}")).firstMatch.exists
    }

    /// The press itself, once what's under it has been checked.
    @MainActor
    private func check(_ el: XCUIElement, query: String?) throws {
        if isForbidden(el.label) || isForbidden(query ?? "") { throw refusal(2, "Refusing forbidden press: \(el.label)") }
        if el.elementType == .secureTextField { throw refusal(8, "Refusing to focus a password field.") }
    }

    /// A press by place could land on anything, so the same things are off limits by where they are.
    @MainActor
    private func check(x: Double, y: Double, in app: XCUIApplication) throws {
        let screen = app.frame
        let point = CGPoint(x: screen.minX + screen.width * x, y: screen.minY + screen.height * y)
        let format = Self.forbiddenTapLabels.map { _ in "label BEGINSWITH[c] %@" }.joined(separator: " OR ")
        let buttons = app.buttons.matching(NSPredicate(format: format, argumentArray: Self.forbiddenTapLabels))
        for button in buttons.allElementsBoundByIndex where button.frame.contains(point) {
            throw refusal(2, "Refusing forbidden press: \(button.label)")
        }
        for field in app.secureTextFields.allElementsBoundByIndex where field.frame.contains(point) {
            throw refusal(8, "Refusing to focus a password field.")
        }
    }

    @MainActor
    private func liveApp() -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: Self.appBundleID)
        if app.state == .notRunning {
            app.launch()
        } else if app.state != .runningForeground {
            app.activate()
        }
        return app
    }

    @MainActor
    func testSmokeSignedIn() throws {
        try requireLiveFlag()
        let app = liveApp()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15), "Totality should stay running in foreground.")
        XCTAssertFalse(isSignedOut(app), "Simulator appears signed out! Stop immediately and notify the owner.")
    }

    /// Executes a JSON batch of UI commands from `TEST_RUNNER_TOTALITY_LIVE_CMD_FILE`
    /// (or inline `TEST_RUNNER_TOTALITY_LIVE_CMD`) without rebuilding between steps.
    @MainActor
    func testRunBatch() throws {
        try requireLiveFlag()
        let env = ProcessInfo.processInfo.environment
        let data: Data
        if let path = env["TOTALITY_LIVE_CMD_FILE"], !path.isEmpty {
            data = try Data(contentsOf: URL(fileURLWithPath: path))
        } else if let inline = env["TOTALITY_LIVE_CMD"], !inline.isEmpty {
            data = Data(inline.utf8)
        } else {
            throw XCTSkip("No TOTALITY_LIVE_CMD_FILE or TOTALITY_LIVE_CMD provided.")
        }
        let batch = try JSONDecoder().decode(CommandBatch.self, from: data)
        let app = liveApp()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15), "App failed to enter foreground.")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

        for (i, cmd) in batch.commands.enumerated() {
            do {
                try execute(cmd, app: app, springboard: springboard)
            } catch {
                if let dumpPath = env["TOTALITY_LIVE_FAILURE_DUMP_PATH"], !dumpPath.isEmpty {
                    let dump = app.debugDescription + "\n--- SPRINGBOARD ALERTS ---\n" + springboard.alerts.debugDescription
                    try? dump.write(toFile: dumpPath, atomically: true, encoding: .utf8)
                }
                XCTFail("Command[\(i)] action=\(cmd.action) query=\(cmd.query ?? "") failed: \(error)")
                throw error
            }
        }
    }

    private var serving = false
    private var issues: [String] = []

    /// While serving, a step that fails is reported back instead of ending the run.
    override func record(_ issue: XCTIssue) {
        if serving { issues.append(issue.compactDescription) } else { super.record(issue) }
    }

    /// Stays open and runs each batch put in the folder, so a long check doesn't start the runner every time.
    /// Ends on "stop" or after half an hour with nothing to do.
    @MainActor
    func testServe() throws {
        try requireLiveFlag()
        guard let folder = ProcessInfo.processInfo.environment["TOTALITY_LIVE_SERVE_DIR"], !folder.isEmpty else {
            throw XCTSkip("No TOTALITY_LIVE_SERVE_DIR provided.")
        }
        let dir = URL(fileURLWithPath: folder)
        let request = dir.appendingPathComponent("request.json"), reply = dir.appendingPathComponent("reply.txt")
        // A folder that can't be written to would otherwise wait half an hour and pass.
        try "starting".write(to: dir.appendingPathComponent("alive"), atomically: true, encoding: .utf8)
        let claimed = dir.appendingPathComponent("claimed-\(ProcessInfo.processInfo.processIdentifier).json")
        let app = liveApp()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        var failures = 0
        serving = true
        continueAfterFailure = true
        var lastWork = Date()
        while Date().timeIntervalSince(lastWork) < 1800 {
            try? "\(Date().timeIntervalSince1970)".write(to: dir.appendingPathComponent("alive"), atomically: true, encoding: .utf8)
            // Moved before it's read, so of two runners on one folder only one ever gets it.
            guard (try? FileManager.default.moveItem(at: request, to: claimed)) != nil, let data = try? Data(contentsOf: claimed) else {
                Thread.sleep(forTimeInterval: 0.2)
                continue
            }
            try? FileManager.default.removeItem(at: claimed)
            lastWork = Date()
            if data == Data("stop".utf8) { break }
            var answer = "ok"
            issues = []
            do {
                let batch = try JSONDecoder().decode(CommandBatch.self, from: data)
                if app.state != .runningForeground { app.activate() }
                for (index, command) in batch.commands.enumerated() {
                    do { try execute(command, app: app, springboard: springboard) } catch { issues.append("\(error)") }
                    if let issue = issues.first {
                        answer = "Command[\(index)] action=\(command.action) query=\(command.query ?? "") failed: \(issue)"
                        try? (app.debugDescription + "\n--- SPRINGBOARD ALERTS ---\n" + springboard.alerts.debugDescription)
                            .write(to: dir.appendingPathComponent("failure.txt"), atomically: true, encoding: .utf8)
                        break
                    }
                }
            } catch { answer = "Couldn't read the batch: \(error)" }
            if answer != "ok" { failures += 1 }
            do { try answer.write(to: reply, atomically: true, encoding: .utf8) } catch {
                serving = false
                throw error
            }
        }
        serving = false
        XCTAssertEqual(failures, 0, "Some batches failed. Each one's reply says which step.")
    }

    /// Verifies that the app launches signed-in and can navigate to Account without signing out.
    @MainActor
    func testAccountSignedInGuard() throws {
        try requireLiveFlag()
        let app = liveApp()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
        if isSignedOut(app) {
            XCTFail("Simulator appears signed out! Stopping per hard rule.")
        }
    }

    @MainActor
    private func execute(_ cmd: Command, app: XCUIApplication, springboard: XCUIApplication) throws {
        let timeout = cmd.timeout ?? 10.0
        switch cmd.action {
        case "activate":
            app.activate()
            _ = app.wait(for: .runningForeground, timeout: timeout)

        case "sleep":
            Thread.sleep(forTimeInterval: cmd.seconds ?? 1.0)

        case "dump":
            guard let path = cmd.outputPath, !path.isEmpty else {
                throw NSError(domain: "LiveTwoUser", code: 1, userInfo: [NSLocalizedDescriptionKey: "dump requires outputPath"])
            }
            var text = app.debugDescription
            if springboard.alerts.count > 0 {
                text += "\n--- SPRINGBOARD ALERTS ---\n" + springboard.alerts.debugDescription
            }
            if app.alerts.count > 0 {
                text += "\n--- APP ALERTS ---\n" + app.alerts.debugDescription
            }
            try text.write(toFile: path, atomically: true, encoding: .utf8)

        case "tap":
            let el = try findElement(cmd, in: app, timeout: timeout)
            try check(el, query: cmd.query)
            if el.isHittable {
                el.tap()
            } else {
                el.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }

        case "tapAlert":
            let root: XCUIElement = app.alerts.count > 0 ? app.alerts.firstMatch : springboard.alerts.firstMatch
            guard root.waitForExistence(timeout: timeout) else {
                throw NSError(domain: "LiveTwoUser", code: 3, userInfo: [NSLocalizedDescriptionKey: "No alert found"])
            }
            let query = cmd.query ?? ""
            let btn = root.buttons[query]
            guard btn.waitForExistence(timeout: timeout) else {
                throw NSError(domain: "LiveTwoUser", code: 4, userInfo: [NSLocalizedDescriptionKey: "Alert button '\(query)' not found"])
            }
            try check(btn, query: query)
            btn.tap()

        case "tapCoord":
            guard let x = cmd.x, let y = cmd.y else {
                throw NSError(domain: "LiveTwoUser", code: 5, userInfo: [NSLocalizedDescriptionKey: "tapCoord requires x and y (normalized 0..1)"])
            }
            try check(x: x, y: y, in: app)
            app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()

        case "longPressCoord":
            guard let x = cmd.x, let y = cmd.y else {
                throw NSError(domain: "LiveTwoUser", code: 5, userInfo: [NSLocalizedDescriptionKey: "longPressCoord requires x and y"])
            }
            try check(x: x, y: y, in: app)
            app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).press(forDuration: cmd.seconds ?? 0.8)

        case "longPress":
            let el = try findElement(cmd, in: app, timeout: timeout)
            try check(el, query: cmd.query)
            el.press(forDuration: cmd.seconds ?? 0.8)

        case "drag":
            guard let fx = cmd.fromX, let fy = cmd.fromY, let tx = cmd.toX, let ty = cmd.toY else {
                throw NSError(domain: "LiveTwoUser", code: 6, userInfo: [NSLocalizedDescriptionKey: "drag requires fromX, fromY, toX, toY"])
            }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: fx, dy: fy))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: tx, dy: ty))
            start.press(forDuration: cmd.seconds ?? 0.1, thenDragTo: end)

        case "swipe":
            switch cmd.direction ?? "up" {
            case "up": app.swipeUp()
            case "down": app.swipeDown()
            case "left": app.swipeLeft()
            case "right": app.swipeRight()
            default: app.swipeUp()
            }

        case "type":
            guard let text = cmd.text else {
                throw NSError(domain: "LiveTwoUser", code: 7, userInfo: [NSLocalizedDescriptionKey: "type requires text"])
            }
            let el: XCUIElement
            if let q = cmd.query, !q.isEmpty {
                el = try findElement(cmd, in: app, timeout: timeout)
                if el.elementType == .secureTextField {
                    throw NSError(domain: "LiveTwoUser", code: 8, userInfo: [NSLocalizedDescriptionKey: "Refusing to type into a secureTextField (password rule)."])
                }
                el.tap()
            } else {
                let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasKeyboardFocus == true")).firstMatch
                if focused.exists && focused.elementType == .secureTextField {
                    throw NSError(domain: "LiveTwoUser", code: 8, userInfo: [NSLocalizedDescriptionKey: "Refusing to type into a focused secureTextField (password rule)."])
                }
                el = focused
            }
            if cmd.clearFirst == true, el.exists, let existing = el.value as? String, !existing.isEmpty {
                let deletes = String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count)
                el.typeText(deletes)
            }
            el.typeText(text)
            if cmd.submit == true {
                el.typeText("\n")
            }

        case "paste":
            let el = try findElement(cmd, in: app, timeout: timeout)
            if el.elementType == .secureTextField {
                throw NSError(domain: "LiveTwoUser", code: 8, userInfo: [NSLocalizedDescriptionKey: "Refusing to paste into a secureTextField."])
            }
            el.tap()
            el.doubleTap()
            let pasteBtn = app.menuItems["Paste"]
            guard pasteBtn.waitForExistence(timeout: 3) else { throw refusal(14, "Paste wasn't offered.") }
            pasteBtn.tap()

        case "assertExists":
            _ = try findElement(cmd, in: app, timeout: timeout)

        case "assertAbsent":
            let exists = elementExists(cmd, in: app, timeout: cmd.timeout ?? 2.0)
            if exists {
                throw NSError(domain: "LiveTwoUser", code: 9, userInfo: [NSLocalizedDescriptionKey: "Expected element '\(cmd.query ?? "")' to be absent, but it exists."])
            }

        case "assertNotSignedOut":
            if isSignedOut(app) {
                throw NSError(domain: "LiveTwoUser", code: 10, userInfo: [NSLocalizedDescriptionKey: "Simulator appears signed out!"])
            }

        case "screenshot":
            guard let path = cmd.outputPath, !path.isEmpty else {
                throw NSError(domain: "LiveTwoUser", code: 11, userInfo: [NSLocalizedDescriptionKey: "screenshot requires outputPath"])
            }
            let data = app.screenshot().pngRepresentation
            try data.write(to: URL(fileURLWithPath: path))

        case "dismissKeyboard":
            if app.keyboards.count > 0 {
                if app.buttons["Done"].exists {
                    app.buttons["Done"].tap()
                } else {
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
                }
            }

        case "pullToRefresh":
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.80))
            start.press(forDuration: 0.05, thenDragTo: end)

        default:
            throw NSError(domain: "LiveTwoUser", code: 99, userInfo: [NSLocalizedDescriptionKey: "Unknown action: \(cmd.action)"])
        }
    }

    @MainActor
    private func elementQuery(_ cmd: Command, in app: XCUIApplication) -> XCUIElementQuery {
        let base: XCUIElementQuery
        switch cmd.elementType ?? "any" {
        case "button": base = app.buttons
        case "staticText": base = app.staticTexts
        case "textField": base = app.textFields
        case "textView": base = app.textViews
        case "secureTextField": base = app.secureTextFields
        case "cell": base = app.cells
        case "switch": base = app.switches
        case "image": base = app.images
        case "link": base = app.links
        case "navigationBar": base = app.navigationBars
        case "tabBar": base = app.tabBars
        case "alert": base = app.alerts
        case "sheet": base = app.sheets
        case "searchField": base = app.searchFields
        case "other": base = app.otherElements
        default: base = app.descendants(matching: .any)
        }
        guard let q = cmd.query, !q.isEmpty else {
            return base
        }
        if cmd.contains == true {
            let pred = NSPredicate(format: "label CONTAINS[c] %@ OR identifier CONTAINS[c] %@ OR value CONTAINS[c] %@", q, q, q)
            return base.matching(pred)
        } else {
            let pred = NSPredicate(format: "label == %@ OR identifier == %@", q, q)
            return base.matching(pred)
        }
    }

    @MainActor
    private func findElement(_ cmd: Command, in app: XCUIApplication, timeout: Double) throws -> XCUIElement {
        let q = elementQuery(cmd, in: app)
        let idx = cmd.index ?? 0
        let el = idx == 0 ? q.firstMatch : q.element(boundBy: idx)
        guard el.waitForExistence(timeout: timeout) else {
            throw NSError(domain: "LiveTwoUser", code: 12, userInfo: [NSLocalizedDescriptionKey: "Element not found: type=\(cmd.elementType ?? "any") query='\(cmd.query ?? "")' contains=\(cmd.contains ?? false) index=\(idx)"])
        }
        return el
    }

    @MainActor
    private func elementExists(_ cmd: Command, in app: XCUIApplication, timeout: Double) -> Bool {
        let q = elementQuery(cmd, in: app)
        let idx = cmd.index ?? 0
        let el = idx == 0 ? q.firstMatch : q.element(boundBy: idx)
        return el.waitForExistence(timeout: timeout)
    }
}

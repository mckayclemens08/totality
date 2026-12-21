import Foundation
import Testing
@testable import TotalityUI

@Suite struct CapabilityBoundaryTests {
    private var root: URL {
        URL(fileURLWithPath: #filePath)
            .standardizedFileURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func swiftFiles(under folders: [String]) throws -> [(path: String, lines: [String])] {
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        var result: [(path: String, lines: [String])] = []
        for folder in folders {
            let base = root.appendingPathComponent(folder)
            let enumerator = try #require(FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil))
            for case let file as URL in enumerator where file.pathExtension == "swift" {
                let text = try String(contentsOf: file, encoding: .utf8)
                let stdPath = file.standardizedFileURL.path
                let relative = stdPath.hasPrefix(rootPrefix) ? String(stdPath.dropFirst(rootPrefix.count)) : stdPath
                result.append((relative, text.components(separatedBy: .newlines)))
            }
        }
        return result.sorted { $0.path < $1.path }
    }

    private func matches(pattern: String, excluding: Set<String> = [], in files: [(path: String, lines: [String])]) -> [String] {
        var hits: [String] = []
        for file in files where !excluding.contains(file.path) {
            for (index, line) in file.lines.enumerated() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.hasPrefix("//") else { continue }
                if trimmed.range(of: pattern, options: .regularExpression) != nil {
                    hits.append("\(file.path):\(index + 1): \(pattern)")
                }
            }
        }
        return hits
    }

    @MainActor @Test func adjustingAnEventPreservesDurationWithoutInvertingTheRange() {
        let start = Date(timeIntervalSince1970: 1000)
        let moved = start.addingTimeInterval(-600)
        for duration in [-30.0, 0, 60, 86_400] {
            let end = EventTimeFields.shiftedEnd(from: start, to: moved, end: start.addingTimeInterval(duration))
            #expect(end.timeIntervalSince(moved) == max(0, duration))
        }
    }

    @Test("Shared capability providers own platform APIs and respect motion/typography/module boundaries")
    func sharedProvidersOwnPlatformCalls() throws {
        let files = try swiftFiles(under: ["Sources", "App/Totality"])
        #expect(files.count > 100)

        let rules: [(String, Set<String>)] = [
            (#"\b(?:UI|NS)Pasteboard\b"#, ["Sources/TotalityUI/Clipboard.swift"]),
            (#"\bDatePicker\s*[(<]"#, ["Sources/TotalityUI/DateTimeField.swift"]),
            (#"\bwithAnimation\s*[(\{]|\.animation\(\)|\$[A-Za-z_]\w*\.animation\("#, ["Sources/TotalityUI/Tokens.swift"]),
            (#"\.photosPicker\s*\("#, ["Sources/TotalityUI/PhotoChooser.swift", "Sources/TotalityPhotos/Views/PhotosHomeView.swift"]),
            (#"\.font\(\.system\("#, [])
        ]

        var violations: [String] = []
        for (pattern, allowed) in rules {
            let scoped = pattern == #"\.font\(\.system\("#
                ? files.filter { !$0.path.hasPrefix("Sources/TotalityUI/") }
                : files
            violations.append(contentsOf: matches(pattern: pattern, excluding: allowed, in: scoped))
        }

        let featureFiles = files.filter { $0.path.hasPrefix("Sources/") }
        violations.append(contentsOf: matches(pattern: #"\bimport Totality(?!Core\b|UI\b)\w+"#, in: featureFiles))

        #expect(violations.isEmpty, "Boundary violations:\n\(violations.sorted().joined(separator: "\n"))")
    }

    @Test("Open capability baselines cannot grow (F11, F17, F18)")
    func openCapabilityBaselinesDoNotGrow() throws {
        let files = try swiftFiles(under: ["Sources"])

        let notificationFiles = Set(files.filter { file in
            !file.path.hasPrefix("Sources/TotalityCore/Notifications/")
                && file.lines.contains {
                    !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") && $0.contains("UNNotificationRequest")
                }
        }.map(\.path))
        // F11 baseline at main a027fd59: NotificationAlarms, WeatherAlertNotices, SystemAIReminders, HealthReminders, SystemTaskReminders.
        #expect(notificationFiles.count <= 5, "New UNNotificationRequest side door(s): \(notificationFiles.sorted())")

        let asyncImageHits = matches(pattern: #"\bAsyncImage\("#, in: files)
        // F17 baseline at main a027fd59: 5 call sites across ProfileView, SpotifyPlaybackSheet, MusicHomeView (2), MusicOverview.
        #expect(asyncImageHits.count <= 5, "New AsyncImage call(s):\n\(asyncImageHits.joined(separator: "\n"))")

        let textEditorFiles = Set(files.filter { file in
            file.lines.contains {
                let code = $0.trimmingCharacters(in: .whitespaces)
                return !code.hasPrefix("//") && code.range(of: #"\bTextEditor\("#, options: .regularExpression) != nil
            }
        }.map(\.path))
        // F18 baseline at main a027fd59: AIHomeView, MailComposeView, MailFoldersView.
        #expect(textEditorFiles.count <= 3, "New TextEditor file(s): \(textEditorFiles.sorted())")
    }
}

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
            (#"\.font\(\.system\("#, []),
            // Choosing, saving, playing, alerting and plain writing each have one provider (2026-12-23).
            (#"\.fileImporter\s*\("#, ["Sources/TotalityUI/FilePicking.swift"]),
            (#"\.fileExporter\s*\("#, ["Sources/TotalityUI/FilePicking.swift"]),
            (#"\bAVPlayer\s*\("#, ["Sources/TotalityUI/MoviePlayer.swift", "Sources/TotalityMusic/Player/MusicAudioPlayer.swift"]),
            (#"\bVideoPlayer\s*\("#, []),
            (#"\bTextEditor\s*\("#, ["Sources/TotalityUI/WritingBox.swift"]),
            (#"\bUNNotificationRequest\s*\("#, [
                "Sources/TotalityCore/Notifications/AlertRequest.swift", "Sources/TotalityCore/Notifications/NotificationHub.swift",
            ]),
            (#"\bAsyncImage\s*\("#, []),
            (#"\bShareLink\s*\("#, ["Sources/TotalityUI/TransferMenus.swift", "Sources/TotalityUI/ScreenParts.swift"]),
            (#"\bMKLocalSearch"#, ["Sources/TotalityTasks/Views/ReminderViews.swift"]),
            (#"\bMKDirections\b|\bgeocodeAddressString\b"#, ["Sources/TotalityCore/Travel/TravelTime.swift"])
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
}

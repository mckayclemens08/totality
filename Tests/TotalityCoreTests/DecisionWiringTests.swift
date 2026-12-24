import Foundation
import Testing

// The app composition root and SwiftUI screens are outside the package test target.
struct DecisionWiringTests {
    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    @Test func noDirectoryControlsOrListingBadges() throws {
        for file in ["NewGroupView", "GroupsHomeTile", "GroupView"] {
            let view = try source("Sources/TotalityGroups/Views/\(file).swift")
            #expect(!view.contains("Toggle(\"Public\""))
            #expect(!view.contains("Text(\"Public\")"))
        }
    }

    @Test func socialRefreshIsRegisteredOutsideHomeAndRemovedOnSignOut() throws {
        let root = try source("App/Totality/RootView.swift")
        let start = try #require(root.range(of: "AppRefresh.shared.extras[\"social\"] = {"))
        let action = root[start.upperBound...].prefix { $0 != "}" }
        #expect(action.contains("removed.contains(.social)"))
        #expect(!action.contains("open == nil"))
        #expect(root[start.upperBound...].prefix(300).contains("social?.refreshForHome()"))
        #expect(root.contains("AppRefresh.shared.extras[\"social\"] = nil"))
    }

    @Test func proxiedWebImagesUseTheDisplayPixelBudget() throws {
        let view = try source("Sources/TotalityWeb/Views/WebResultsView.swift")
        #expect(view.contains("await model.thumbnail(thumbnail)"))
        #expect(view.contains("DownsampledImage(data: bytes"))
        #expect(view.contains("max(proxy.size.width, proxy.size.height) * scale"))
        #expect(!view.contains("PlatformImage(data:"))
    }

    @Test func managedPickerAndTypedCommandsOpenTheSameScreens() throws {
        let chat = try source("Sources/TotalityMessages/Views/ChatView.swift")
        #expect(chat.contains("model.isManaged ? ComposerSlashCommand.suggestions"))
        #expect(chat.contains("openCommand(command, words:"))
        #expect(chat.contains("openCommand(slash, words:"))
        let root = try source("App/Totality/RootView.swift")
        for route in ["startEvent(titled: words, in: group)", "documentDraft = (group.room, words)",
                      "NewTaskRequest(title: words)", "askGroupSources(group: group.room, question: words)"] {
            #expect(root.contains(route))
        }
    }
}

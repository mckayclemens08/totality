import Foundation
import SwiftUI
import Testing
import TotalityCore
@testable import TotalityUI

struct BottomBarTests {
    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func source(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    @Test func aButtonIsLitOnlyOnItsOwnScreen() {
        for module in ModuleID.allCases {
            let expected: MainNavTab? = module == .web ? .web : module == .ai ? .ask : nil
            #expect(MainNavTab.lit(in: module) == expected, "\(module)")
        }
    }

    @Test func pagesWithTheirOwnBackArrowShowNoBar() {
        #expect(!MainNavTab.showsBar(in: .calls, inChatList: true, inMailList: true))
        #expect(!MainNavTab.showsBar(in: .social, inChatList: true, inMailList: true, inSocialList: false))
        #expect(MainNavTab.showsBar(in: .social, inChatList: false, inMailList: false))
        #expect(!MainNavTab.showsBar(in: .messages, inChatList: false, inMailList: true))
        #expect(!MainNavTab.showsBar(in: .mail, inChatList: true, inMailList: false))
        #expect(MainNavTab.showsBar(in: .messages, inChatList: true, inMailList: false))
        #expect(MainNavTab.showsBar(in: .mail, inChatList: false, inMailList: true))
        #expect(MainNavTab.showsBar(in: .contacts, inChatList: false, inMailList: false))
    }

    @Test func aListRunsOnBehindTheBarButNotPastItsSidesOrTop() {
        let list = CGRect(x: 0, y: 100, width: 390, height: 600)
        let clip = OpenBelow().path(in: list)
        #expect(clip.contains(CGPoint(x: 195, y: list.maxY + 120)))
        #expect(!clip.contains(CGPoint(x: -1, y: 300)))
        #expect(!clip.contains(CGPoint(x: list.maxX + 1, y: 300)))
        #expect(!clip.contains(CGPoint(x: 195, y: list.minY - 1)))
    }

    @Test func theSharedBarIsAnInsetAndNoModuleListSlicesAboveIt() throws {
        let shell = try source("App/Totality/RootView.swift")
        #expect(shell.contains(".safeAreaInset(edge: .bottom, spacing: 0) { moduleNavigation(module) }"))
        #expect(shell.contains("current: MainNavTab.lit(in: module),"))
        for path in ["Sources/TotalityMessages/Views/MessagesHomeView.swift",
                     "Sources/TotalityContacts/Views/ContactsHomeView.swift"] {
            let text = try source(path)
            #expect(text.contains(".clippedAboveBar()"), "\(path)")
            #expect(!text.contains(".clipped()"), "\(path)")
        }
    }

    /// The shell's inset stops at a `NavigationStack`: without this Social's tabs sat under the bar.
    @Test func everyModuleStackClearsTheBarOnItsFrontPage() throws {
        for module in ["AI", "Calendar", "Mail", "Messages", "Music", "Photos", "Reader", "Social"] {
            let text = try source("Sources/Totality\(module)/Views/\(module)HomeView.swift")
            #expect(text.contains(".clearsBottomBar()"), "\(module)")
        }
        #expect(try source("App/Totality/RootView.swift").contains(".environment(\\.bottomBarInset, coveredByBar(module))"))
    }
}

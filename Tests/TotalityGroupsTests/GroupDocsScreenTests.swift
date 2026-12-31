import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

@MainActor
struct GroupDocsScreenTests {
    private func row(_ title: String, _ kind: GroupDocKind = .reader, restricted: Bool = false, items: Int? = nil) -> GroupDocRowItem {
        GroupDocRowItem(
            doc: GroupDoc(room: "!d:x", docKind: kind, restricted: restricted, order: 0),
            preview: GroupDocPreview(docID: nil, title: title, itemCount: items, isComplete: true, isClosed: false, hasUnreadable: false),
            accessLevel: 100
        )
    }

    @Test func wikiShowsTheProfileNameAndHandlesMissingProfiles() {
        #expect(WikiScreen.authorName("dana", shown: "Dana Lee") == "Dana Lee")
        #expect(WikiScreen.authorName("dana", shown: nil) == "Dana")
        #expect(WikiScreen.authorName("dana", shown: "@dana") == "Dana")
    }

    #if DEBUG
    @Test func docsFixturesStayInDocsAndAccessHasTheFolder() async throws {
        let rooms = FakeRooms()
        for flag in ["new", "fail", "sample"] {
            let state = GroupsModel.docsLaunchState(flag)
            let model = GroupsModel(rooms: rooms)
            model.applyDebugDocs(state: state, page: state == "sample" ? "access" : "gdocs")
            let group = try #require(model.group(GroupsModel.debugTrailCrew))
            await model.loadDocs(in: group)
            switch (flag, model.shownDocsState(of: group)) {
            case ("new", .empty), ("fail", .error): break
            case ("sample", .ready(let rows)):
                let file = try #require(rows.first { $0.folderName != nil })
                #expect(file.preview.folder.last == "Uintas trip")
                #expect(model.canManageAccess(of: file.doc, in: group, accessLevel: file.accessLevel))
                let check = await DocumentAccessView.check { try await model.docAccessSnapshot(file.doc, in: group) }
                guard case .ready(let snapshot) = check else { Issue.record("No access list"); return }
                #expect(snapshot.access(for: .member) == .edit)
                #expect(snapshot.overrides.map(\.username) == ["sam"])
            default: Issue.record("Wrong Docs state for \(state)")
            }
        }
        #expect(rooms.accessCheckReads.isEmpty)
    }
    #endif

    @Test func docsPresentationWiring() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) throws -> String {
            try String(contentsOf: root.appending(path: path), encoding: .utf8)
        }
        let home = try source("Sources/TotalityUI/Home/HomeView.swift")
        #expect(home.contains("groupScreen == nil ? .home : MainNavTab.lit(in: .groups)"))
        #expect(home.contains("height: HomePillBar.height + Space.s6"))
        let views = "Sources/TotalityGroups/Views/"
        let add = try source(views + "GroupAddSheet.swift")
        for title in ["New", "Add from"] {
            #expect(add.contains("SectionLabel(\"\(title)\", sentenceCase: true)"))
        }
        #expect(add.contains(".height(height)") && add.contains(".presentationDragIndicator(.visible)"))
        #expect(add.contains("ScrollView {") && add.contains(".onGeometryChange"))
        let group = try source(views + "GroupView.swift")
        #expect(group.contains(".navigationDestination(item: $wikiPage)"))
        let wiki = try source(views + "WikiView.swift")
        #expect(wiki.contains(".clearsBottomBar()") && wiki.contains("bodyFont: Typeface.body"))
        let docs = try source(views + "GroupDocsView.swift")
        for title in ["Pause", "Cancel", "Access"] {
            #expect(docs.contains("\"\(title)\", expands: true, primaryText: true"))
        }
        let access = try source(views + "DocumentAccessView.swift")
        #expect(access.contains("\"+ Add a person\", expands: true, primaryText: true"))
        let launch = try source("App/Totality/InstantOpenSupport.swift")
        #expect(launch.contains("GroupsModel.docsLaunchState(rawState)"))
        let app = try source("App/Totality/RootView.swift")
        #expect(app.contains("request.scrollPosition == \"gdocs\""))
        #expect(app.contains("applyDebugDocs(state: (requestedDebugLaunch?.state ?? launch.state)"))
    }

    @Test func rowsSayWhatTheyAre() {
        #expect(GroupDocLook.row(row("Backcountry permit.pdf")).title == "Backcountry permit")
        #expect(GroupDocLook.row(row("Backcountry permit.pdf")).subtitle == "PDF")
        #expect(GroupDocLook.row(row("Naomi ridge.JPG")).subtitle == "Photo")
        #expect(GroupDocLook.row(row("Trip v2.5")).title == "Trip v2.5")
        #expect(GroupDocLook.row(row("Packing", .list, items: 9)).subtitle == "List · 9 items")
        #expect(GroupDocLook.row(row("Garden plan", .database)).subtitle == "Database")
        #expect(GroupDocLook.row(row("Route notes", restricted: true)).subtitle == "Doc · Restricted")
    }

    @Test func chipsSortDocsFromLists() {
        #expect(GroupDocsView.Filter.files.holds(.reader))
        #expect(!GroupDocsView.Filter.files.holds(.list))
        #expect(GroupDocsView.Filter.lists.holds(.database))
        #expect(GroupDocsView.Filter.all.holds(.list))
        #expect(!GroupDocsView.Filter.wiki.holds(.reader))
    }

    @Test func theAccessLineSaysWhoCanDoWhat() {
        #expect(GroupDocAccessLine.words(members: .edit, guests: .view) == "Members can edit, guests can view")
        #expect(GroupDocAccessLine.words(members: .comment, guests: .noAccess) == "Members can comment, guests can’t open it")
    }
}

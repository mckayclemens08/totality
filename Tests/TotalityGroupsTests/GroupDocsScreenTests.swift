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

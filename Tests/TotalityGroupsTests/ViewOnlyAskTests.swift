import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

@MainActor
@Suite("View-only Ask (A6)")
struct ViewOnlyAskTests {
    @Test func viewOnlyOptionMarksOnDeviceOnly() {
        let viewOnly = AskSourceOption(kind: .doc(room: "!d:x"), title: "Notes", detail: "Group · Doc", onDeviceOnly: true)
        let editable = AskSourceOption(kind: .doc(room: "!e:x"), title: "Plan", detail: "Group · Doc")
        #expect(viewOnly.onDeviceOnly == true)
        #expect(editable.onDeviceOnly == false)
    }
}

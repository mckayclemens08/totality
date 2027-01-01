import Foundation
import Testing
@testable import TotalityCore

struct GroupUpdatesTests {
    private let a = UUID(), b = UUID(), c = UUID()

    private func file(_ item: UUID, stamp: String = "1", sent: Set<UUID> = [], at: TimeInterval = 0) -> GroupOrigin.File {
        GroupOrigin.File(item: item, stamp: stamp, hash: nil, sent: sent, at: Date(timeIntervalSince1970: at))
    }

    @Test func changedNewAndGone() {
        let inDoc: Set<UUID> = [a, b], itemA = UUID(), itemB = UUID(), itemC = UUID(), fresh = UUID()
        // c was taken out of the group, so it's neither changed nor new again.
        let origin = GroupOrigin(doc: "!d", files: [a: file(itemA), b: file(itemB), c: file(itemC)])
        let plan = GroupUpdatePlan(origin: origin, inDoc: inDoc, originals: [
            .init(item: itemA, stamp: "2"), .init(item: itemC, stamp: "9"), .init(item: fresh, stamp: "1"),
        ])
        #expect(plan.touched == [a] && plan.gone == [b] && plan.new == [fresh])
        let same = GroupUpdatePlan(origin: origin, inDoc: inDoc, originals: [
            .init(item: itemA, stamp: "1"), .init(item: itemB, stamp: "1"), .init(item: itemC, stamp: "1"),
        ])
        #expect(same.touched.isEmpty && same.new.isEmpty && same.gone.isEmpty)
    }

    @Test func twoDevicesKeepTheLaterWordAndEverythingSent() {
        let item = UUID()
        let one = GroupOrigin(doc: "!d", files: [a: file(item, stamp: "1", sent: [b], at: 1)])
        let two = GroupOrigin(doc: "!d", files: [a: file(item, stamp: "2", sent: [c], at: 2)])
        let merged = GroupOrigin.merged(one, two)
        #expect(merged == GroupOrigin.merged(two, one))
        #expect(merged.files[a]?.stamp == "2" && merged.files[a]?.sent == [b, c])
    }

    @Test func olderVersionsAreOfferedForThirtyDaysAndCommentsKnowTheirs() {
        func version(_ day: Double) -> GroupFileVersion {
            GroupFileVersion(
                attachment: GroupDocAttachment(id: UUID(), filename: "a", byteCount: 1, location: "x", keyData: Data(), chunked: true),
                author: "dana", date: Date(timeIntervalSince1970: day * 86_400)
            )
        }
        let all = [version(0), version(10), version(50)]
        #expect(GroupFileVersion.offered(all, now: Date(timeIntervalSince1970: 60 * 86_400)) == [all[2], all[1]])
        #expect(GroupFileVersion.offered(all, now: Date(timeIntervalSince1970: 90 * 86_400)) == [all[2]])
        #expect(GroupFileVersion.version(of: Date(timeIntervalSince1970: 20 * 86_400), in: all) == all[1])
        #expect(GroupFileVersion.version(of: Date(timeIntervalSince1970: 51 * 86_400), in: all) == nil)
    }
}

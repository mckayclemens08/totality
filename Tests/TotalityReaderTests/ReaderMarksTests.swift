import Foundation
import PDFKit
import Testing
import TotalityCore
@testable import TotalityReader

@Suite struct ReaderMarksTests {
    private let item = UUID()

    private func mark(_ passage: String, color: ReaderMark.Color = .yellow) -> ReaderMark {
        ReaderMark(kind: .highlight, color: color, spots: [PageSpot(page: 0, rects: [MarkRect(CGRect(x: 1, y: 2, width: 30, height: 10))])], passage: passage)
    }

    @Test func marksMadeOnTwoDevicesBothStayEitherWayRound() {
        var one = ReaderMarks(item: item), two = ReaderMarks(item: item)
        one.add(mark("first"))
        two.add(mark("second"))
        let merged = ReaderMarks.merged(one, two)
        #expect(Set(merged.shown.map(\.mark.passage)) == ["first", "second"])
        #expect(merged == ReaderMarks.merged(two, one))
        #expect(merged == ReaderMarks.merged(merged, one))
    }

    @Test func oneMarkChangedOnTwoDevicesKeepsBothVersions() throws {
        var start = ReaderMarks(item: item)
        let first = start.add(mark("words"))
        var one = start, two = start
        var blue = start.shown[0].mark
        blue.color = .blue
        one.replace(first, with: blue)
        two.replace(first, erased: true)
        var pink = blue
        pink.color = .pink
        var three = start
        three.replace(first, with: pink)
        let merged = ReaderMarks.merged(ReaderMarks.merged(one, two), three)
        #expect(Set(merged.shown.map(\.mark.color)) == [.blue, .pink])
    }

    @Test func anErasedMarkStaysErasedAgainstAnOlderCopy() {
        var old = ReaderMarks(item: item)
        let first = old.add(mark("words"))
        var new = old
        let second = new.replace(first, with: mark("words", color: .green))
        new.replace(second!, erased: true)
        #expect(ReaderMarks.merged(old, new).shown.isEmpty)
    }

    @Test func aFileDeletedForGoodLosesItsMarksAndPassword() {
        var one = ReaderMarks(item: item)
        one.add(mark("words"))
        one.keep(password: "made-up-pdf-word")
        var gone = ReaderMarks(item: item)
        gone.wipe()
        let merged = ReaderMarks.merged(one, gone)
        #expect(merged.shown.isEmpty && merged.password == nil)
    }

    @Test func printingTheRecordShowsNoPasswordOrWords() {
        var marks = ReaderMarks(item: item)
        marks.add(mark("secret words"))
        marks.keep(password: "made-up-pdf-word")
        let printed = "\(marks) \(String(reflecting: marks))"
        #expect(!printed.contains("made-up-pdf-word") && !printed.contains("secret words"))
    }

    @Test func marksAndPasswordAreSealedAndComeBackOnASecondDevice() async throws {
        let key = try ContentRootKey.generate()
        let oneStore = MemoryBlobStore(), twoStore = MemoryBlobStore()
        let one = ReadingPlaceBook(store: oneStore, rootKey: key)
        let two = ReadingPlaceBook(store: twoStore, rootKey: key)
        let added = mark("secret words")
        try await one.changeMarks(of: item) {
            $0.add(added)
            $0.keep(password: "made-up-pdf-word")
        }
        let other = mark("from the second device")
        try await two.changeMarks(of: item) { $0.add(other) }

        let id = try #require(try await one.sealedObjectIDs().first)
        let sent = try #require(try await one.verifiedObject(id))
        #expect(sent.kind == .readerPlaces)
        #expect(sent.meta.range(of: Data("secret words".utf8)) == nil)
        #expect(sent.meta.range(of: Data("made-up-pdf-word".utf8)) == nil)

        // Both changed: the server's copy is taken and merged.
        let local = try #require(try await two.sealedObject(id))
        _ = try await two.resolveConflict(local: local, remote: sent)
        try await two.store(sent, ifLocalHash: local.hash)
        let kept = try await two.marks(of: item)
        #expect(Set(kept.shown.map(\.mark.passage)) == ["secret words", "from the second device"])
        #expect(kept.password == "made-up-pdf-word")
        #expect(try await two.sealedHash(of: id) != sent.hash)

        let third = ReadingPlaceBook(store: MemoryBlobStore(), rootKey: key)
        try await third.store(sent, ifLocalHash: nil)
        #expect(try await third.marks(of: item).shown.map(\.mark.passage) == ["secret words"])
        #expect(try await third.sealedHash(of: id) == sent.hash)
    }

    @Test func anotherPersonsKeyOpensNoMarks() async throws {
        let store = MemoryBlobStore()
        let mine = ReadingPlaceBook(store: store, rootKey: try .generate())
        let added = mark("private")
        try await mine.changeMarks(of: item) { $0.add(added) }
        let id = try #require(try await mine.sealedObjectIDs().first)
        let sent = try #require(try await mine.sealedObject(id))

        let theirs = ReadingPlaceBook(store: MemoryBlobStore(), rootKey: try .generate())
        await #expect(throws: (any Error).self) { try await theirs.store(sent, ifLocalHash: nil) }
        #expect(try await theirs.marks(of: item).shown.isEmpty)
        #expect(try await ReadingPlaceBook(store: store, rootKey: try .generate()).marks(of: item).shown.isEmpty)
    }

    @Test @MainActor func drawingMarksLeavesTheFileAsItCameAndErasingTakesThemOff() throws {
        let original = try lockedOrPlainPDF(password: nil)
        let copy = original
        let document = try #require(PDFDocument(data: original))
        var marks = ReaderMarks(item: item)
        let revision = marks.add(mark("words"))
        PDFMarks.show(marks.shown, on: document)
        PDFMarks.show(marks.shown, on: document)
        #expect(document.page(at: 0)?.annotations.count == 1)
        marks.replace(revision, erased: true)
        PDFMarks.show(marks.shown, on: document)
        #expect(document.page(at: 0)?.annotations.isEmpty == true)
        #expect(original == copy)
    }

    @Test func aPasswordIsKeptOnlyAfterItOpensTheFile() async throws {
        let data = try lockedOrPlainPDF(password: "made-up-pdf-word")
        let source = try #require(PDFSource.open(data))
        #expect(source.isLocked)
        #expect(!source.unlock("wrong"))
        #expect(source.unlock("made-up-pdf-word"))
        let large = try #require(PDFSource.open(data, wholeLimit: 1))
        #expect(large.isLocked && !large.unlock("wrong") && large.unlock("made-up-pdf-word"))
    }

    private func lockedOrPlainPDF(password: String?) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 200, height: 200)
        let info = password.map {
            [kCGPDFContextUserPassword as String: $0, kCGPDFContextOwnerPassword as String: $0] as CFDictionary
        }
        let consumer = try #require(CGDataConsumer(data: data))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, info))
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }
}

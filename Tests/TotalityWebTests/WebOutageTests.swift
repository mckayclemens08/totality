import Foundation
import Testing
@testable import TotalityWeb

@MainActor
struct WebOutageTests {
    private static let nothingAnswered = resultsJSON([], partial: true)

    private func model(_ answer: @escaping @Sendable (FakeGateway.Sent) -> (Int, Data)) -> (WebModel, host: String) {
        let (client, host) = FakeGateway.client(answer: answer)
        return (WebModel(client: client), host)
    }

    @Test("A service that fails is never 'no results', in Web or in Ask", arguments: [
        (200, resultsJSON([], partial: true)), (200, Data("<html>".utf8)), (200, Data("{}".utf8)), (502, Data()), (504, Data()),
    ])
    func failure(status: Int, body: Data) async throws {
        let (model, host) = model { _ in (status, body) }
        model.submit("tram 28")
        try await until { model.current.search.phase != .searching }
        #expect(model.current.search.phase == .failed(.unavailable))
        #expect(WebResultsView.words(for: .unavailable).title == "Search is down")
        await #expect(throws: WebSearchError.unavailable) { _ = try await model.searchForAsk("tram 28") }
        #expect(FakeGateway.requests(to: host).count == 2)
    }

    @Test func aSearchThatFindsNothingStaysEmpty() async throws {
        let (model, _) = model { _ in (200, resultsJSON([])) }
        model.submit("tram 28")
        try await until { model.current.search.phase != .searching }
        #expect(model.current.search.phase == .done)
        #expect(try await model.searchForAsk("tram 28").isEmpty)
    }

    @Test func retryAsksTheSameThingOnceAndRecovers() async throws {
        let counter = Counter()
        let (model, host) = model { _ in counter.next() == 1 ? (502, Data()) : (200, resultsJSON(["Tram"])) }
        model.submit("tram 28")
        try await until { model.current.search.phase != .searching }
        model.retry()
        try await until { model.current.search.phase != .searching }
        #expect(model.current.search.results.map(\.title) == ["Tram"])
        #expect(FakeGateway.requests(to: host).map { $0.body["query"] as? String } == ["tram 28", "tram 28"])
    }

    @Test func aFailedNextPageSaysSoAndRetryAsksForItOnce() async throws {
        let counter = Counter()
        let (model, host) = model { sent in
            if sent.body["page"] as? Int == 1 { return (200, resultsJSON(["One"])) }
            return counter.next() == 1 ? (502, Data()) : (200, resultsJSON(["Two"]))
        }
        model.submit("tram 28")
        try await until { model.current.search.phase != .searching }
        model.loadMore()
        try await until { model.current.search.moreFailed == .unavailable }
        #expect(model.current.search.results.map(\.title) == ["One"])
        model.loadMore()
        model.loadMore()
        try await until { model.current.search.page == 2 }
        #expect(model.current.search.moreFailed == nil)
        #expect(model.current.search.results.map(\.title) == ["One", "Two"])
        #expect(FakeGateway.requests(to: host).count == 3)
    }

    @Test func aSearchInAnotherTabDoesNotStrandTheFirst() async throws {
        let (model, _) = model { sent in
            if sent.body["query"] as? String == "slow" { Thread.sleep(forTimeInterval: 0.2) }
            return (200, resultsJSON([sent.body["query"] as? String ?? ""]))
        }
        model.submit("slow")
        let first = model.current
        model.newTab()
        model.submit("quick")
        try await until { first.search.phase == .done && model.current.search.phase == .done }
        #expect(first.search.results.map(\.title) == ["slow"])
    }

    @Test func anAccountThatLeavesTakesItsOutstandingSearchWithIt() async throws {
        let (model, _) = model { _ in
            Thread.sleep(forTimeInterval: 0.2)
            return (200, resultsJSON(["Theirs"]))
        }
        model.submit("tram 28")
        await model.use(account: "someone-else")
        try await Task.sleep(for: .milliseconds(400))
        #expect(model.current.search.query.isEmpty)
        #expect(model.current.search.results.isEmpty)
    }

    /// The words searched are in no log: nothing in Web writes to one.
    @Test func webWritesToNoLog() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources/TotalityWeb")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var read = 0
        for case let file as URL in files where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            read += 1
            for call in ["print(", "NSLog(", "os_log(", "Logger(", "debugPrint(", "dump("] {
                #expect(!text.contains(call), "\(file.lastPathComponent) has \(call)")
            }
        }
        #expect(read > 3)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int {
        lock.withLock {
            count += 1
            return count
        }
    }
}

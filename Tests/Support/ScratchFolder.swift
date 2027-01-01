import Foundation
import Testing

/// Gives each test a folder of its own, removed when that test ends however it ends, so big test files never
/// pile up on the Mac and tests running side by side never share one.
struct ScratchFolder: SuiteTrait, TestTrait, TestScoping {
    @TaskLocal static var current: URL?
    static var root: URL {
        guard let current else { preconditionFailure("Add ScratchFolder() to this test or suite") }
        return current
    }

    var isRecursive: Bool { true }

    // Scope each parameterized case independently, including suite initialization.
    func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? {
        testCase == nil ? nil : self
    }

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        try await Self.with(function)
    }

    static func with(_ work: @Sendable () async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("totality-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer {
            do { try FileManager.default.removeItem(at: folder) }
            catch { Issue.record(error) }
        }
        try await $current.withValue(folder) { try await work() }
    }
}

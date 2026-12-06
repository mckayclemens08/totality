import Testing
@testable import TotalityAccount

@Test func aFailedReaderUploadSaysWhereAndWhyWithoutContent() {
    let line = SyncModel.describe("doc/file/note: AccountError TotalityAccount.AccountError 0")
    #expect(line.hasPrefix("A Reader item didn’t sync: the server turned it down."))
    #expect(line.contains("AccountError"))
}

@Test func anOfflineFailureSaysTheServerCouldntBeReached() {
    let line = SyncModel.describe("task/task_list: URLError NSURLErrorDomain -1009")
    #expect(line.hasPrefix("A task didn’t sync: the server couldn’t be reached."))
}

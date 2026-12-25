import Foundation
import Testing
import TotalityCore
@testable import TotalityReader

private let clientID = "204117362514-q4f8kd2lmz0x7r1t9vbn3c6hwyas5pe0.apps.googleusercontent.com"
let driveOwner = "mckay.clemens@gmail.com"

/// Keeps Keychain items in memory, so a test's Google connections never touch the real Keychain.
final class MemoryKeys: KeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    /// Fails every read, as a Keychain can just after launch or while the device is locked.
    var failLoads = false

    func load(_ name: String) throws -> Data? {
        if failLoads { throw KeyStoreError.unexpectedStatus(-25308) }
        return lock.withLock { items[name] }
    }
    func save(_ data: Data, as name: String) throws { lock.withLock { items[name] = data } }
    func delete(_ name: String) throws { _ = lock.withLock { items.removeValue(forKey: name) } }
}

/// Stands in for Google: the token endpoint, the revoke endpoint, and Drive's file listings.
final class FakeDrive: GoogleHTTP, @unchecked Sendable {
    private let lock = NSLock()
    /// Each parent's children, as Drive lists them. "root" is My Drive, "shared" is Shared with me.
    var children: [String: [[String: Any]]] = [:]
    var status = 200
    var errorBody: [String: Any] = ["error": ["message": "no"]]
    /// Each file's bytes, and each Google format's export, by file ID.
    var contents: [String: Data] = [:]
    var exports: [String: Data] = [:]
    private(set) var downloads: [URLComponents] = []
    /// What someone else does in Drive while a file is on its way.
    var duringDownload: (() -> Void)?
    /// What was saved over each file, and the new files made, in order.
    private(set) var saved: [String: Data] = [:]
    private(set) var created: [(name: String, parent: String, body: Data)] = []
    private(set) var asked: [URLComponents] = []
    private(set) var revoked = 0
    /// Drive's list of changes, oldest first: what changed, the folder it's in now, and whether it went.
    private(set) var changeLog: [(id: String, parent: String?, removed: Bool)] = []
    /// True when Drive no longer has the starting points it gave out.
    var forgetsChangeTokens = false
    /// Every search query Drive was sent, as its `q`.
    private(set) var searched: [String] = []
    var searches: [String] { lock.withLock { searched } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = try #require(request.url)
        if url == GoogleSignIn.tokenURL { return answer(200, ["access_token": "ya29.drive"]) }
        if url == GoogleSignIn.revokeURL {
            lock.withLock { revoked += 1 }
            return answer(200, [:])
        }
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer ya29.drive")
        #expect(url.host == "www.googleapis.com")
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        lock.withLock { asked.append(components) }
        if status == 0 { return (Data("<html>".utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!) }
        if status != 200 { return answer(status, errorBody) }
        let query = Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
        if components.path == "/drive/v3/changes/startPageToken" {
            return lock.withLock { answer(200, ["startPageToken": String(changeLog.count + 1)]) }
        }
        if components.path == "/drive/v3/changes" {
            guard !forgetsChangeTokens, let start = query["pageToken"].flatMap(Int.init) else { return answer(404, errorBody) }
            return lock.withLock {
                let changes: [[String: Any]] = changeLog.dropFirst(max(0, start - 1)).map { change in
                    change.removed ? ["fileId": change.id, "removed": true] : ["fileId": change.id, "removed": false, "file": ["parents": change.parent.map { [$0] } ?? []]]
                }
                return answer(200, ["changes": changes, "newStartPageToken": String(changeLog.count + 1)])
            }
        }
        let filePrefix = "/drive/v3/files/", uploadPrefix = "/upload/drive/v3/files"
        if components.path.hasPrefix(uploadPrefix + "/"), request.httpMethod == "PATCH" {
            let id = String(components.path.dropFirst(uploadPrefix.count + 1))
            #expect(query["uploadType"] == "media")
            let body = request.httpBody ?? Data()
            return lock.withLock {
                saved[id] = body
                contents[id] = body
                guard let updated = bump(id, size: body.count) else { return answer(404, errorBody) }
                return answer(200, updated)
            }
        }
        if components.path == uploadPrefix, request.httpMethod == "POST" {
            #expect(query["uploadType"] == "multipart")
            let body = request.httpBody ?? Data()
            let text = String(decoding: body, as: UTF8.self)
            let json = try #require(text.range(of: "{").flatMap { start in text.range(of: "}", range: start.lowerBound..<text.endIndex).map { text[start.lowerBound...$0.lowerBound] } })
            let metadata = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            let name = try #require(metadata["name"] as? String)
            let parent = try #require((metadata["parents"] as? [String])?.first)
            let file = driveFile("1new\(created.count)", name, mime: metadata["mimeType"] as? String ?? "text/plain", size: body.count, version: "1")
            lock.withLock {
                created.append((name, parent, body))
                children[parent, default: []].append(file)
                changeLog.append((file["id"] as! String, parent, false))
            }
            return answer(200, file)
        }
        if components.path.hasPrefix(filePrefix), query["alt"] == nil, !components.path.hasSuffix("/export") {
            let id = String(components.path.dropFirst(filePrefix.count))
            guard var file = lock.withLock({ children.values.joined().first { $0["id"] as? String == id } }) else { return answer(404, errorBody) }
            file["parents"] = lock.withLock { children.filter { $0.value.contains { $0["id"] as? String == id } }.map(\.key) }
            return answer(200, file)
        }
        if components.path.hasSuffix("/export") {
            lock.withLock { downloads.append(components) }
            let id = components.path.dropFirst("/drive/v3/files/".count).dropLast("/export".count)
            guard let data = exports[String(id)] else { return answer(404, errorBody) }
            return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        if query["alt"] == "media" {
            lock.withLock { downloads.append(components) }
            let id = String(components.path.dropFirst("/drive/v3/files/".count))
            guard let data = contents[id] else { return answer(404, errorBody) }
            duringDownload?()
            return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        #expect(components.path == "/drive/v3/files")
        let q = try #require(query["q"])
        if q.hasPrefix("fullText contains ") {
            lock.withLock { searched.append(q) }
            #expect(query["fields"]?.contains("parents") == true)
            // Each quoted word, unescaped as Drive would read it.
            let words = q.components(separatedBy: "fullText contains '").dropFirst().map { part in
                var word = "", escaped = false
                for character in part {
                    if escaped { word.append(character); escaped = false } else if character == "\\" { escaped = true } else if character == "'" { break } else { word.append(character) }
                }
                return word
            }
            let found: [[String: Any]] = lock.withLock {
                children.flatMap { parent, files in
                    files.filter { file in
                        guard file["mimeType"] as? String != DriveEntry.folderMime, let id = file["id"] as? String else { return false }
                        let text = (file["name"] as? String ?? "") + " " + String(decoding: contents[id] ?? Data(), as: UTF8.self)
                        return words.allSatisfy { text.localizedCaseInsensitiveContains($0) }
                    }.map { file in file.merging(["parents": [parent]]) { $1 } }
                }
            }
            return answer(200, ["files": found])
        }
        let parent: String
        if q.hasPrefix("sharedWithMe = true") {
            parent = "shared"
        } else {
            let quoted = try #require(q.split(separator: "'").first)
            parent = String(quoted)
        }
        var files = children[parent] ?? []
        if q.contains("mimeType = '\(DriveEntry.folderMime)'") {
            files = files.filter { $0["mimeType"] as? String == DriveEntry.folderMime }
        }
        // Two pages, to check paging.
        if query["pageToken"] == nil, files.count > 1 {
            return answer(200, ["files": Array(files.prefix(1)), "nextPageToken": "page-2"])
        }
        return answer(200, ["files": query["pageToken"] == nil ? files : Array(files.dropFirst())])
    }

    var listings: [URLComponents] { lock.withLock { asked }.filter { $0.path == "/drive/v3/files" } }
    /// The folders listed, by ID, in order. A second page of the same listing doesn't count again.
    var listedFolders: [String] {
        listings.filter { $0.queryItems?.contains { $0.name == "pageToken" } != true }.compactMap { $0.queryItems?.first { $0.name == "q" }?.value?.split(separator: "'").first.map(String.init) }
    }

    /// A file added to a folder elsewhere, which Drive's changes then say.
    func add(_ file: [String: Any], to parent: String) {
        lock.withLock {
            children[parent, default: []].append(file)
            changeLog.append((file["id"] as! String, parent, false))
        }
    }

    /// A file deleted elsewhere.
    func remove(_ id: String) {
        lock.withLock {
            for parent in children.keys { children[parent]?.removeAll { $0["id"] as? String == id } }
            changeLog.append((id, nil, true))
        }
    }
    var savedFiles: [String: Data] { lock.withLock { saved } }
    var createdFiles: [(name: String, parent: String, body: Data)] { lock.withLock { created } }

    /// Someone else changes a file in Drive.
    func changeElsewhere(_ id: String) {
        lock.withLock { _ = bump(id, size: nil) }
    }

    /// A new version, as Drive gives one after any change. Called with the lock held.
    private func bump(_ id: String, size: Int?) -> [String: Any]? {
        for (parent, files) in children {
            guard let index = files.firstIndex(where: { $0["id"] as? String == id }) else { continue }
            var file = files[index]
            let version = Int(file["version"] as? String ?? "0")! + 1
            file["version"] = String(version)
            file["modifiedTime"] = "2026-11-13T0\(min(version, 9)):00:00Z"
            if let size { file["size"] = String(size) }
            children[parent]?[index] = file
            changeLog.append((id, parent, false))
            return file
        }
        return nil
    }
    var downloaded: [URLComponents] { lock.withLock { downloads } }

    private func answer(_ status: Int, _ body: [String: Any]) -> (Data, HTTPURLResponse) {
        (try! JSONSerialization.data(withJSONObject: body), HTTPURLResponse(url: GoogleSignIn.tokenURL, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!)
    }
}

func driveFolder(_ id: String, _ name: String) -> [String: Any] {
    ["id": id, "name": name, "mimeType": DriveEntry.folderMime, "modifiedTime": "2026-11-12T18:04:11.512Z", "capabilities": ["canEdit": true]]
}

func driveFile(_ id: String, _ name: String, mime: String, size: Int? = nil, version: String = "7") -> [String: Any] {
    var file: [String: Any] = ["id": id, "name": name, "mimeType": mime, "modifiedTime": "2026-11-12T18:04:11Z", "version": version, "capabilities": ["canEdit": true]]
    if let size { file["size"] = String(size) }
    return file
}

struct DriveSetup {
    let drive: GoogleDrive
    let accounts: GoogleAccounts
    let store: MemoryBlobStore
    let rootKey: ContentRootKey
    let cache: MemoryBlobStore
}

func makeDrive(
    _ fake: FakeDrive, keys: MemoryKeys = MemoryKeys(), store: MemoryBlobStore = MemoryBlobStore(),
    cache: MemoryBlobStore = MemoryBlobStore(), rootKey: ContentRootKey? = nil, granted: Set<String>? = [DriveAPI.scope]
) throws -> DriveSetup {
    let accounts = GoogleAccounts(signIn: try #require(GoogleSignIn(clientID: clientID, http: fake)), keychain: keys)
    if let granted { try accounts.keep(address: driveOwner, refreshToken: "1//shared", granted: granted) }
    let key = try rootKey ?? .generate()
    let clock = Clock()
    let drive = GoogleDrive(accounts: accounts, store: store, cache: cache, rootKey: key, now: { clock.tick() })
    return DriveSetup(drive: drive, accounts: accounts, store: store, rootKey: key, cache: cache)
}

/// Moves on a second every time it's read, so "opened longest ago" is always clear.
final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var seconds: TimeInterval = 1_794_000_000
    func tick() -> Date { lock.withLock { seconds += 1; return Date(timeIntervalSince1970: seconds) } }
    func advance(by interval: TimeInterval) { lock.withLock { seconds += interval } }
}

@Suite struct DriveConnectTests {
    @Test func anAccountConnectedForCalendarIsOneTapAwayFromDrive() async throws {
        let fake = FakeDrive()
        let setup = try makeDrive(fake, granted: ["https://www.googleapis.com/auth/calendar.readonly"])
        #expect(try await setup.drive.connections() == [DriveAccount(address: driveOwner, allowsDrive: false)])
        let authorization = try #require(await setup.drive.authorization(for: driveOwner))
        let asked = try #require(URLComponents(url: authorization.url, resolvingAgainstBaseURL: false)?.queryItems)
        let value = { (name: String) in asked.first { $0.name == name }?.value }
        // Incremental consent on the same account: Google keeps Calendar and asks only for Drive.
        #expect(value("include_granted_scopes") == "true")
        #expect(value("login_hint") == driveOwner)
        #expect(value("scope")?.split(separator: " ").contains("https://www.googleapis.com/auth/drive") == true)
        // Without Drive allowed there's no token, so nothing in Drive is read.
        await #expect(throws: DriveProblem.notAllowed) { try await setup.drive.folders(in: .myDrive, account: driveOwner) }
        #expect(fake.listings.isEmpty)
    }

    @Test func choosesOnlyFoldersAndChecksWhatGoogleSends() async throws {
        let fake = FakeDrive()
        fake.children["root"] = [
            driveFolder("1AbC_school-notes", "School notes"),
            driveFile("1pdfReading", "Reading.pdf", mime: "application/pdf", size: 4_000),
            driveFolder("bad id'or'1=1", "Sneaky"),
            driveFolder("1Rec1pes", "Recipes\n\u{202E}gpj.exe"),
        ]
        let setup = try makeDrive(fake)
        let folders = try await setup.drive.folders(in: .myDrive, account: driveOwner)
        #expect(folders.map(\.id) == ["1AbC_school-notes", "1Rec1pes"])
        #expect(folders.allSatisfy { $0.isFolder })
        // Line breaks and direction tricks can't reach a row.
        #expect(folders[1].name == "Recipesgpj.exe")
        let first = try #require(fake.listings.first?.queryItems)
        let q = try #require(first.first { $0.name == "q" }?.value)
        #expect(q == "'root' in parents and trashed = false and mimeType = '\(DriveEntry.folderMime)'")
        #expect(fake.listings.count == 2)
    }

    @Test func aFolderIDThatIsntDrivesNeverReachesAQuery() async throws {
        let fake = FakeDrive()
        let setup = try makeDrive(fake)
        await #expect(throws: DriveProblem.unexpected) {
            try await setup.drive.folders(in: .folder(id: "x' or name contains 'a", name: "Sneaky"), account: driveOwner)
        }
        #expect(fake.listings.isEmpty)
    }

    @Test func sharedWithMeListsFoldersOthersShared() async throws {
        let fake = FakeDrive()
        fake.children["shared"] = [driveFolder("1team", "Book club")]
        let setup = try makeDrive(fake)
        #expect(try await setup.drive.folders(in: .sharedWithMe, account: driveOwner).map(\.name) == ["Book club"])
    }

    @Test func saysWhenTheDriveAPIIsntTurnedOn() async throws {
        let fake = FakeDrive()
        fake.status = 403
        fake.errorBody = ["error": ["errors": [["reason": "accessNotConfigured"]], "status": "PERMISSION_DENIED"]]
        let setup = try makeDrive(fake)
        await #expect(throws: DriveProblem.notSetUp) { try await setup.drive.folders(in: .myDrive, account: driveOwner) }
        fake.status = 401
        await #expect(throws: DriveProblem.expired) { try await setup.drive.folders(in: .myDrive, account: driveOwner) }
    }

    @Test func drivesScopeCountsAsItsOwnUse() {
        #expect(GoogleUse.uses(of: [DriveAPI.scope]) == [.drive])
    }
}

@Suite struct DriveLinkTests {
    @Test func linksAreSealedAndKeptAcrossLaunches() async throws {
        let fake = FakeDrive()
        let setup = try makeDrive(fake)
        let notes = DriveEntry(id: "1AbC_school-notes", name: "School notes", mime: DriveEntry.folderMime)
        try await setup.drive.link(notes, account: driveOwner)
        // Linking twice keeps one.
        try await setup.drive.link(notes, account: driveOwner)

        let reopened = GoogleDrive(accounts: setup.accounts, store: setup.store, rootKey: setup.rootKey)
        let links = try await reopened.links()
        #expect(links.map(\.name) == ["School notes"])
        #expect(links.first?.account == driveOwner)

        // Storage shows only an ID: no folder name, Drive ID or address.
        for name in try setup.store.names() {
            #expect(!name.contains("School") && !name.contains("1AbC") && !name.contains("gmail"))
            let blob = try #require(try setup.store.read(name))
            for secret in ["School notes", "1AbC_school-notes", driveOwner] {
                #expect(blob.range(of: Data(secret.utf8)) == nil)
            }
        }
    }

    @Test func onlyFoldersCanBeLinked() async throws {
        let setup = try makeDrive(FakeDrive())
        let file = DriveEntry(id: "1pdfReading", name: "Reading.pdf", mime: "application/pdf")
        await #expect(throws: DriveProblem.unexpected) { try await setup.drive.link(file, account: driveOwner) }
        #expect(try await setup.drive.links().isEmpty)
    }

    @Test func unlinkingForgetsOnlyThatFolder() async throws {
        let setup = try makeDrive(FakeDrive())
        try await setup.drive.link(DriveEntry(id: "1notes", name: "School notes", mime: DriveEntry.folderMime), account: driveOwner)
        let recipes = try await setup.drive.link(DriveEntry(id: "1recipes", name: "Recipes", mime: DriveEntry.folderMime), account: driveOwner)
        try await setup.drive.unlink(recipes)
        #expect(try await setup.drive.links().map(\.name) == ["School notes"])
    }

    @Test func aDisconnectedAccountsLinksDontShow() async throws {
        let setup = try makeDrive(FakeDrive())
        try await setup.drive.link(DriveEntry(id: "1notes", name: "School notes", mime: DriveEntry.folderMime), account: driveOwner)
        try setup.accounts.forget(driveOwner)
        #expect(try await setup.drive.links().isEmpty)
    }

    @Test func nothingIsWrittenAfterClosing() async throws {
        let setup = try makeDrive(FakeDrive())
        await setup.drive.close()
        await #expect(throws: ReaderError.closed) {
            try await setup.drive.link(DriveEntry(id: "1notes", name: "School notes", mime: DriveEntry.folderMime), account: driveOwner)
        }
        #expect(try setup.store.names().isEmpty)
    }
}

@Suite struct DriveTwoUserTests {
    @Test("User 2 never sees user 1's linked Drive folders")
    func user2SeesNoLinks() async throws {
        let fake = FakeDrive()
        let keys = MemoryKeys()
        let user1 = try makeDrive(fake, keys: keys)
        try await user1.drive.link(DriveEntry(id: "1diary", name: "Private diary", mime: DriveEntry.folderMime), account: driveOwner)

        // Same device storage, and even the same Google account still connected, but user 2's own key.
        let user2 = GoogleDrive(accounts: user1.accounts, store: user1.store, rootKey: try .generate())
        #expect(try await user2.links().isEmpty)
        // User 2 linking their own folder doesn't bring user 1's back.
        try await user2.link(DriveEntry(id: "1mine", name: "Mine", mime: DriveEntry.folderMime), account: driveOwner)
        #expect(try await user2.links().map(\.name) == ["Mine"])
    }
}

@Suite struct DriveBrowseTests {
    private func linked(_ fake: FakeDrive, store: MemoryBlobStore = MemoryBlobStore()) async throws -> DriveSetup {
        fake.children["1notes"] = [
            driveFolder("1week1", "Week 1"),
            driveFile("1essay", "Essay.md", mime: "text/markdown", size: 2_400),
            driveFile("1doc", "Lecture notes", mime: DriveEntry.googleDocMime),
        ]
        fake.children["1week1"] = [driveFile("1reading", "Reading.pdf", mime: "application/pdf", size: 81_000)]
        let setup = try makeDrive(fake, store: store)
        try await setup.drive.link(DriveEntry(id: "1notes", name: "School notes", mime: DriveEntry.folderMime), account: driveOwner)
        return setup
    }

    @Test func aLinkedFolderListsEverythingInsideAndKeepsIt() async throws {
        let fake = FakeDrive()
        let setup = try await linked(fake)
        #expect(try await setup.drive.kept("1notes", account: driveOwner) == nil)
        let listing = try await setup.drive.refresh("1notes", account: driveOwner)
        #expect(listing.entries.map(\.name) == ["Week 1", "Essay.md", "Lecture notes"])
        #expect(listing.entries[1].size == 2_400)
        #expect(listing.entries[1].version == "7")
        // Kept sealed, so the folder opens at once next time, even offline.
        fake.status = 500
        let reopened = GoogleDrive(accounts: setup.accounts, store: setup.store, rootKey: setup.rootKey)
        #expect(try await reopened.kept("1notes", account: driveOwner)?.entries.count == 3)
        for name in try setup.store.names() {
            let blob = try #require(try setup.store.read(name))
            #expect(blob.range(of: Data("Essay".utf8)) == nil)
        }
    }

    @Test func onlyFoldersInsideALinkedOneCanBeRead() async throws {
        let fake = FakeDrive()
        fake.children["1private"] = [driveFile("1tax", "Taxes.pdf", mime: "application/pdf")]
        let setup = try await linked(fake)
        // Not linked and not inside a linked folder: refused without asking Google.
        await #expect(throws: DriveProblem.notFound) { try await setup.drive.refresh("1private", account: driveOwner) }
        #expect(fake.listings.isEmpty)
        // A subfolder becomes readable once its linked parent has been listed.
        await #expect(throws: DriveProblem.notFound) { try await setup.drive.refresh("1week1", account: driveOwner) }
        try await setup.drive.refresh("1notes", account: driveOwner)
        #expect(try await setup.drive.refresh("1week1", account: driveOwner).entries.map(\.name) == ["Reading.pdf"])
    }

    @Test func unlinkingDropsEverythingKeptUnderIt() async throws {
        let fake = FakeDrive()
        let store = MemoryBlobStore()
        let setup = try await linked(fake, store: store)
        try await setup.drive.refresh("1notes", account: driveOwner)
        try await setup.drive.refresh("1week1", account: driveOwner)
        // The device's state, the shared record, and two listings.
        #expect(try store.names().count == 4)
        let link = try #require(try await setup.drive.links().first)
        try await setup.drive.unlink(link)
        // Only the two state blobs are left, and nothing inside can be read any more.
        #expect(try store.names().count == 2)
        #expect(try await setup.drive.kept("1week1", account: driveOwner) == nil)
        await #expect(throws: DriveProblem.notFound) { try await setup.drive.refresh("1week1", account: driveOwner) }
    }

    @Test func refreshingEverythingReadsLinkedAndOpenedFolders() async throws {
        let fake = FakeDrive()
        let setup = try await linked(fake)
        try await setup.drive.refresh("1notes", account: driveOwner)
        try await setup.drive.refresh("1week1", account: driveOwner)
        fake.children["1week1"] = [driveFile("1reading2", "Reading, week 2.pdf", mime: "application/pdf")]
        let result = await setup.drive.refreshAll()
        #expect(result.problems.isEmpty)
        #expect(try await setup.drive.kept("1week1", account: driveOwner)?.entries.map(\.name) == ["Reading, week 2.pdf"])
    }

    @Test func aProblemKeepsWhatWasThereAndSaysSo() async throws {
        let fake = FakeDrive()
        let setup = try await linked(fake)
        try await setup.drive.refresh("1notes", account: driveOwner)
        fake.status = 404
        let result = await setup.drive.refreshAll()
        #expect(result.problems == ["\(driveOwner)/1notes": .notFound])
        #expect(try await setup.drive.kept("1notes", account: driveOwner)?.entries.count == 3)
    }

    @Test func anAccountDisconnectedElsewhereLeavesNothingBehind() async throws {
        let fake = FakeDrive()
        let store = MemoryBlobStore()
        let setup = try await linked(fake, store: store)
        try await setup.drive.refresh("1notes", account: driveOwner)
        try setup.accounts.forget(driveOwner)
        _ = await setup.drive.refreshAll()
        #expect(try store.names().count == 2)
        try setup.accounts.keep(address: driveOwner, refreshToken: "1//again", granted: [DriveAPI.scope])
        #expect(try await setup.drive.links().isEmpty)
    }

    /// The crash of 2026-11-21: a Keychain read that failed just after launch read as "not connected",
    /// and the refresh then forgot the linked folders on every device. Unreadable is not disconnected.
    @MainActor @Test func anUnreadableSignInForgetsNothingAndNeverOffersConnect() async throws {
        let fake = FakeDrive()
        fake.children["1notes"] = [driveFile("1essay", "Essay.md", mime: "text/markdown", size: 2_400)]
        let keys = MemoryKeys()
        let setup = try makeDrive(fake, keys: keys)
        try await setup.drive.link(DriveEntry(id: "1notes", name: "School notes", mime: DriveEntry.folderMime), account: driveOwner)
        try await setup.drive.refresh("1notes", account: driveOwner)

        keys.failLoads = true
        await #expect(throws: KeyStoreError.self) { try await setup.drive.connections() }
        let result = await setup.drive.refreshAll()
        #expect(result.signInUnreadable)
        let model = DriveModel(drive: setup.drive)
        await model.load()
        #expect(model.signInUnreadable)
        #expect(!model.needsConnecting(driveOwner))
        #expect(model.links.map(\.folderID) == ["1notes"])
        #expect(await model.refreshAll(force: true) == .failed(DriveModel.signInUnreadableMessage))

        keys.failLoads = false
        _ = await setup.drive.refreshAll()
        #expect(try await setup.drive.links().map(\.folderID) == ["1notes"])
        #expect(try await setup.drive.kept("1notes", account: driveOwner)?.entries.count == 1)
        await model.load()
        #expect(!model.signInUnreadable && !model.needsConnecting(driveOwner))
    }

    @MainActor @Test func theQuietRefreshAsksGoogleOnlyEveryFewMinutes() async throws {
        let fake = FakeDrive()
        let setup = try await linked(fake)
        let model = DriveModel(drive: setup.drive)
        await model.load()
        #expect(await model.refreshAll(force: false) == .done)
        let asked = fake.listings.count
        #expect(asked > 0)
        #expect(await model.refreshAll(force: false) == .done)
        #expect(fake.listings.count == asked)
        // A pull always asks.
        #expect(await model.refreshAll(force: true) == .done)
        #expect(fake.listings.count > asked)
    }

    @MainActor @Test func aFolderShowsWhatWasKeptThenWhatsFresh() async throws {
        let fake = FakeDrive()
        let setup = try await linked(fake)
        let model = DriveModel(drive: setup.drive)
        await model.open("1notes", account: driveOwner)
        #expect(model.listing("1notes", account: driveOwner)?.entries.count == 3)
        fake.status = 0
        await model.refresh("1notes", account: driveOwner)
        #expect(model.listing("1notes", account: driveOwner)?.entries.count == 3)
        #expect(model.problem("1notes", account: driveOwner) == .unexpected)
    }
}

@Suite struct DriveBrowseTwoUserTests {
    @Test("User 2 never sees user 1's kept Drive listings")
    func user2SeesNoListings() async throws {
        let fake = FakeDrive()
        fake.children["1diary"] = [driveFile("1entry", "Entry.md", mime: "text/markdown")]
        let user1 = try makeDrive(fake)
        try await user1.drive.link(DriveEntry(id: "1diary", name: "Private diary", mime: DriveEntry.folderMime), account: driveOwner)
        try await user1.drive.refresh("1diary", account: driveOwner)

        let user2 = GoogleDrive(accounts: user1.accounts, store: user1.store, rootKey: try .generate())
        #expect(try await user2.kept("1diary", account: driveOwner) == nil)
        // User 1's folder isn't linked for user 2, so it can't be read through user 2's Reader at all.
        let before = fake.listings.count
        await #expect(throws: DriveProblem.notFound) { try await user2.refresh("1diary", account: driveOwner) }
        #expect(fake.listings.count == before)
    }
}

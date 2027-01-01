import Foundation

/// Publishing group docs and public form links (docs/publishing-spec.md). A published page or form is a public,
/// unencrypted copy that a person chose to make. The private doc or database stays end to end encrypted.
public struct PublishedPageStatus: Equatable, Sendable {
    public let slug: String
    public let publishedAt: Date
    public let updatedAt: Date
    /// You published it, so you can update or unpublish it.
    public let mine: Bool

    public init(slug: String, publishedAt: Date, updatedAt: Date, mine: Bool) {
        self.slug = slug; self.publishedAt = publishedAt; self.updatedAt = updatedAt; self.mine = mine
    }

    public var url: URL { Publishing.pageURL(slug) }
}

public struct PublicFormStatus: Equatable, Sendable {
    public let slug: String
    public let accepting: Bool
    public let pausedForQuestions: Bool
    public let mine: Bool
    /// Answers waiting on the server; only the publisher sees the count.
    public let waiting: Int?

    public init(slug: String, accepting: Bool, mine: Bool, waiting: Int?, pausedForQuestions: Bool = false) {
        self.pausedForQuestions = pausedForQuestions
        self.slug = slug; self.accepting = accepting; self.mine = mine; self.waiting = waiting
    }

    public func shouldAccept(formOpen: Bool) -> Bool {
        formOpen && (accepting || pausedForQuestions)
    }

    public var url: URL { Publishing.formURL(slug) }
}

/// A public form question: what the signed-out page shows and checks.
public struct PublicFormQuestion: Codable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let kind: String
    public let required: Bool
    public let options: [String]

    public init(id: UUID, name: String, kind: String, required: Bool, options: [String]) {
        self.id = id; self.name = name; self.kind = kind; self.required = required; self.options = options
    }
}

/// One answer sent through a public link, waiting for the publisher's phone.
public struct PublicFormAnswer: Equatable, Sendable {
    public let id: UUID
    public let answers: [UUID: String]
    public let sentAt: Date

    public init(id: UUID, answers: [UUID: String], sentAt: Date) {
        self.id = id; self.answers = answers; self.sentAt = sentAt
    }
}

public enum PublishingError: Error, Equatable, Sendable {
    case notSignedIn, offline, taken, alreadyPublished, rejected, failed
}

public protocol PublishingService: Sendable {
    func page(doc: UUID) async throws -> PublishedPageStatus?
    func publish(doc: UUID, slug: String, title: String, groupName: String, body: String) async throws
    func updatePage(doc: UUID, title: String, groupName: String, body: String) async throws
    /// Takes a doc's page down, whoever published it.
    func unpublish(doc: UUID) async throws

    func form(_ form: UUID) async throws -> PublicFormStatus?
    func openForm(_ form: UUID, slug: String, title: String, groupName: String, questions: [PublicFormQuestion]) async throws
    func updateForm(_ form: UUID, title: String, groupName: String, questions: [PublicFormQuestion], accepting: Bool) async throws
    /// Decision A7 (X31): pauses a public form without touching its questions (avoids violating 1–40 question check).
    func pauseForm(_ form: UUID) async throws
    func closeForm(_ form: UUID) async throws
    func waitingAnswers(_ form: UUID) async throws -> [PublicFormAnswer]
    func deleteAnswer(_ id: UUID) async throws
}

public extension PublishingService {
    func pauseForm(_ form: UUID) async throws {
        throw PublishingError.rejected
    }
}

/// What a doc or form screen needs to publish: the service and the name of the group that holds a room.
public struct PublishingContext: Sendable {
    public let service: any PublishingService
    public let groupName: @MainActor @Sendable (_ room: String) -> String?

    public init(service: any PublishingService, groupName: @escaping @MainActor @Sendable (_ room: String) -> String?) {
        self.service = service
        self.groupName = groupName
    }
}

public enum Publishing {
    public static let base = URL(string: "https://app.usetotality.com")!

    public static func pageURL(_ slug: String) -> URL { base.appending(path: "p/" + slug) }
    public static func formURL(_ slug: String) -> URL { base.appending(path: "f/" + slug) }

    /// Lowercase letters and digits joined by single hyphens, at most 60 characters: the server's slug rule.
    public static func slugPart(_ text: String, fallback: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        var out = ""
        var pendingHyphen = false
        for scalar in folded.unicodeScalars {
            if ("a"..."z").contains(Character(scalar)) || ("0"..."9").contains(Character(scalar)) {
                if pendingHyphen && !out.isEmpty { out.append("-") }
                pendingHyphen = false
                out.unicodeScalars.append(scalar)
            } else {
                pendingHyphen = true
            }
            if out.count >= 60 { break }
        }
        out = String(out.prefix(60))
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? fallback : out
    }

    /// A page title within the server's 1–300 characters.
    public static func cleanTitle(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Untitled" : String(trimmed.prefix(300))
    }

    /// A group name within the server's 1–80 characters.
    public static func cleanGroup(_ name: String?) -> String {
        let trimmed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Group" : String(trimmed.prefix(80))
    }

    /// `<group>/<name>`, with a short random suffix on the name when `suffixed`, for when the plain one is taken.
    public static func slug(group: String, name: String, suffixed: Bool = false) -> String {
        var tail = slugPart(name, fallback: "page")
        if suffixed {
            let chars = Array("abcdefghjkmnpqrstuvwxyz23456789")
            var head = String(tail.prefix(55))
            while head.hasSuffix("-") { head.removeLast() }
            tail = head + "-" + String((0..<4).map { _ in chars.randomElement()! })
        }
        return slugPart(group, fallback: "group") + "/" + tail
    }

    /// Publishes, retrying with a suffixed slug while the plain one is taken.
    /// A private doc has no group: `group` is empty, and its address starts with `owner`'s username.
    public static func publish(_ service: any PublishingService, doc: UUID, group: String, owner: String = "", title: String, body: String) async throws {
        for attempt in 0..<4 {
            do {
                return try await service.publish(doc: doc, slug: slug(group: group.isEmpty ? owner : group, name: title, suffixed: attempt > 0),
                                                 title: title, groupName: group, body: body)
            } catch PublishingError.taken where attempt < 3 {
                continue
            }
        }
    }

    public static func openForm(_ service: any PublishingService, form: UUID, group: String, title: String,
                                questions: [PublicFormQuestion]) async throws {
        for attempt in 0..<4 {
            do {
                return try await service.openForm(form, slug: slug(group: group, name: title, suffixed: attempt > 0),
                                                  title: title, groupName: group, questions: questions)
            } catch PublishingError.taken where attempt < 3 {
                continue
            }
        }
    }
}

/// Publishing on Totality's Supabase with the signed-in person's own token.
public final class RestPublishing: PublishingService {
    private let base: URL
    private let key: String
    private let token: @Sendable () async throws -> String
    private let session: URLSession

    public init(base: URL, publishableKey: String, token: @escaping @Sendable () async throws -> String, session: URLSession = .shared) {
        self.base = base
        self.key = publishableKey
        self.token = token
        self.session = session
    }

    private struct PageRow: Decodable { let slug: String; let published_at: Date; let updated_at: Date; let mine: Bool }
    private struct FormRow: Decodable { let slug: String; let accepting: Bool; let mine: Bool; let waiting: Int?; let paused_for_questions: Bool? }
    private struct AnswerRow: Decodable { let id: UUID; let answers: [String: String]; let created_at: Date }

    public func page(doc: UUID) async throws -> PublishedPageStatus? {
        let rows: [PageRow] = try decode(try await send("rest/v1/rpc/published_page_for_doc", body: ["p_doc": doc.uuidString]))
        return rows.first.map { PublishedPageStatus(slug: $0.slug, publishedAt: $0.published_at, updatedAt: $0.updated_at, mine: $0.mine) }
    }

    public func publish(doc: UUID, slug: String, title: String, groupName: String, body: String) async throws {
        _ = try await send("rest/v1/published_pages", body: [
            "doc_id": doc.uuidString, "slug": slug, "title": title, "group_name": groupName.isEmpty ? NSNull() : groupName, "body": body,
        ], prefer: "return=minimal")
    }

    public func updatePage(doc: UUID, title: String, groupName: String, body: String) async throws {
        let data = try await send("rest/v1/published_pages?doc_id=eq.\(doc.uuidString)", method: "PATCH", body: [
            "title": title, "group_name": groupName.isEmpty ? NSNull() : groupName, "body": body,
        ], prefer: "return=representation")
        if (try? JSONSerialization.jsonObject(with: data) as? [Any])?.isEmpty == true { throw PublishingError.rejected }
    }

    /// Takes the page down. Any member who knows the doc's ID can, so a page no admin made can't get stuck.
    public func unpublish(doc: UUID) async throws {
        _ = try await send("rest/v1/rpc/unpublish_page_for_doc", body: ["p_doc": doc.uuidString])
    }

    public func form(_ form: UUID) async throws -> PublicFormStatus? {
        let rows: [FormRow] = try decode(try await send("rest/v1/rpc/public_form_for_form", body: ["p_form": form.uuidString]))
        return rows.first.map { PublicFormStatus(slug: $0.slug, accepting: $0.accepting, mine: $0.mine, waiting: $0.waiting, pausedForQuestions: $0.paused_for_questions == true) }
    }

    public func openForm(_ form: UUID, slug: String, title: String, groupName: String, questions: [PublicFormQuestion]) async throws {
        _ = try await send("rest/v1/public_forms", body: [
            "form_id": form.uuidString, "slug": slug, "title": title, "group_name": groupName,
            "questions": try Self.json(questions), "accepting": true,
        ], prefer: "return=minimal")
    }

    public func updateForm(_ form: UUID, title: String, groupName: String, questions: [PublicFormQuestion], accepting: Bool) async throws {
        let data = try await send("rest/v1/public_forms?form_id=eq.\(form.uuidString)", method: "PATCH", body: [
            "title": title, "group_name": groupName, "questions": try Self.json(questions), "accepting": accepting, "paused_for_questions": false,
        ], prefer: "return=representation")
        if (try? JSONSerialization.jsonObject(with: data) as? [Any])?.isEmpty == true { throw PublishingError.rejected }
    }

    public func pauseForm(_ form: UUID) async throws {
        let data = try await send("rest/v1/public_forms?form_id=eq.\(form.uuidString)&accepting=eq.true", method: "PATCH", body: [
            "accepting": false, "paused_for_questions": true,
        ], prefer: "return=representation")
        if (try? JSONSerialization.jsonObject(with: data) as? [Any])?.isEmpty == true { throw PublishingError.rejected }
    }

    public func closeForm(_ form: UUID) async throws {
        _ = try await send("rest/v1/public_forms?form_id=eq.\(form.uuidString)", method: "DELETE", prefer: "return=minimal")
    }

    public func waitingAnswers(_ form: UUID) async throws -> [PublicFormAnswer] {
        let rows: [AnswerRow] = try decode(try await send(
            "rest/v1/public_form_responses?form_id=eq.\(form.uuidString)&select=id,answers,created_at&order=created_at.asc&limit=200",
            method: "GET"))
        return rows.map { row in
            PublicFormAnswer(id: row.id, answers: Dictionary(uniqueKeysWithValues: row.answers.compactMap { key, value in
                UUID(uuidString: key).map { ($0, value) }
            }), sentAt: row.created_at)
        }
    }

    public func deleteAnswer(_ id: UUID) async throws {
        _ = try await send("rest/v1/public_form_responses?id=eq.\(id.uuidString)", method: "DELETE", prefer: "return=minimal")
    }

    private static func json(_ questions: [PublicFormQuestion]) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(questions))
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            let precise = ISO8601DateFormatter()
            precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = precise.date(from: text) ?? ISO8601DateFormatter().date(from: text) { return date }
            throw PublishingError.failed
        }
        do { return try decoder.decode(T.self, from: data) } catch { throw PublishingError.failed }
    }

    private func send(_ path: String, method: String = "POST", body: [String: Any]? = nil, prefer: String? = nil) async throws -> Data {
        guard let url = URL(string: path, relativeTo: base) else { throw PublishingError.failed }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "apikey")
        if let prefer { request.setValue(prefer, forHTTPHeaderField: "Prefer") }
        let token: String
        do { token = try await self.token() } catch { throw PublishingError.notSignedIn }
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is URLError {
            throw PublishingError.offline
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw Self.error(status: status, data: data) }
        return data
    }

    /// The server's refusal, matched but never shown.
    static func error(status: Int, data: Data) -> PublishingError {
        let answer = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let code = answer["code"] as? String
        let detail = (answer["details"] as? String ?? "") + (answer["message"] as? String ?? "")
        if status == 401 { return .notSignedIn }
        if code == "23505" { return detail.contains("slug") ? .taken : .alreadyPublished }
        if status == 403 || code == "42501" || code == "23514" { return .rejected }
        return .failed
    }
}

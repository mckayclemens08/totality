import Foundation

/// Board times and ranked settings on Totality's Supabase, with the signed-in person's own token. A time is sent
/// as the climb's seconds, length and gain, the OpenStreetMap trail and the season: never the route. The server
/// keeps the day it arrived.
public final class RestHikeBoards: HikeBoardService {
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

    private struct SettingsRow: Codable { var enabled: Bool; var visibility: String; var trim_meters: Int }
    private struct EntryRow: Decodable {
        let rank: Int; let time_id: UUID; let handle: String; let display_name: String?; let seconds: Int; let mine: Bool
    }

    public func settings() async throws -> RankedSettings {
        let data = try await send(path: "rest/v1/hike_ranked_settings?select=enabled,visibility,trim_meters", method: "GET")
        guard let row = try JSONDecoder().decode([SettingsRow].self, from: data).first else { return RankedSettings() }
        return RankedSettings(
            enabled: row.enabled, audience: BoardAudience(rawValue: row.visibility) ?? .onlyMe,
            trimMetres: RankedSettings.trims.contains(row.trim_meters) ? row.trim_meters : 402
        )
    }

    public func save(_ settings: RankedSettings) async throws {
        let row = SettingsRow(enabled: settings.enabled, visibility: settings.audience.rawValue, trim_meters: settings.trimMetres)
        _ = try await send(
            path: "rest/v1/hike_ranked_settings?on_conflict=owner_id", method: "POST", body: try JSONEncoder().encode([row]),
            prefer: "resolution=merge-duplicates,return=minimal"
        )
    }

    public func submit(trailRef: String, season: String, seconds: Int, metres: Int, gain: Int) async throws {
        _ = try await rpc("submit_hike_time", ["p_trail": trailRef, "p_season": season, "p_seconds": seconds, "p_meters": metres, "p_gain": gain])
    }

    public func board(trailRef: String, season: String?, scope: BoardScope) async throws -> [BoardEntry] {
        // Decision A12: backend RPC accepts "everyone" or "following"; group filtering runs client-side
        // to include only members who opted into sharing with that group.
        let rpcScope = scope == .group ? BoardScope.everyone.rawValue : scope.rawValue
        let args: [String: Any] = ["p_trail": trailRef, "p_season": season ?? NSNull(), "p_scope": rpcScope]
        return try JSONDecoder().decode([EntryRow].self, from: try await rpc("hike_board", args)).map {
            BoardEntry(rank: $0.rank, timeID: $0.time_id, handle: $0.handle, displayName: $0.display_name, seconds: $0.seconds, mine: $0.mine)
        }
    }

    public func flag(_ time: UUID, reason: FlagReason) async throws {
        _ = try await rpc("flag_hike_time", ["p_time": time.uuidString.lowercased(), "p_reason": reason.rawValue])
    }

    private func rpc(_ name: String, _ args: [String: Any]) async throws -> Data {
        try await send(path: "rest/v1/rpc/" + name, method: "POST", body: try JSONSerialization.data(withJSONObject: args))
    }

    private func send(path: String, method: String, body: Data? = nil, prefer: String? = nil) async throws -> Data {
        guard let url = URL(string: path, relativeTo: base) else { throw BoardError.failed }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "apikey")
        if let prefer { request.setValue(prefer, forHTTPHeaderField: "Prefer") }
        let token: String
        do { token = try await self.token() } catch { throw BoardError.notSignedIn }
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.httpBody = body
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is URLError {
            throw BoardError.offline
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw Self.error(status: status, data: data) }
        return data
    }

    /// The server's refusal, matched but never shown.
    static func error(status: Int, data: Data) -> BoardError {
        let answer = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let message = answer["message"] as? String ?? ""
        if status == 401 || message.contains("not signed in") { return .notSignedIn }
        if message.contains("wrong climb") { return .wrongClimb }
        // A check the row failed, or a season that's passed, won't change by sending again.
        if message.contains("wrong season") || answer["code"] as? String == "23514" || answer["code"] as? String == "22P02" { return .rejected }
        if message.contains("ranked is off") { return .rankedOff }
        if message.contains("unlikely speed") { return .unlikelySpeed }
        if message.contains("too many") { return .tooMany }
        return .failed
    }
}

import Foundation

public enum FoodLookupError: Error, Equatable, Sendable {
    case signedOut, limitReached, offline, unavailable
}

/// Finds foods by name or barcode (issue 304, answers 1 and 2).
public protocol FoodLookup: Sendable {
    func search(_ query: String) async throws -> [FoodItem]
    /// Nil when no database knows the barcode.
    func barcode(_ code: String) async throws -> FoodItem?
}

/// Asks the gateway on Totality's server, which asks USDA FoodData Central and Open Food Facts. The
/// databases never see this device, and the USDA key lives only on the server. What's searched goes in the
/// body of a POST, so it's never part of an address, and nothing is cached here.
public struct FoodClient: FoodLookup {
    public static let server = URL(string: "https://usetotality.com")!

    private let server: URL
    private let session: URLSession
    private let token: @Sendable () async throws -> String

    public init(server: URL = FoodClient.server, session: URLSession? = nil, token: @escaping @Sendable () async throws -> String) {
        self.server = server
        self.token = token
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.urlCache = nil
            configuration.httpCookieStorage = nil
            configuration.timeoutIntervalForRequest = 15
            self.session = URLSession(configuration: configuration)
        }
    }

    private struct Answer: Decodable { let foods: [FoodItem] }

    public func search(_ query: String) async throws -> [FoodItem] {
        try await ask(["query": query])
    }

    public func barcode(_ code: String) async throws -> FoodItem? {
        try await ask(["barcode": code]).first
    }

    private func ask(_ body: [String: String]) async throws -> [FoodItem] {
        let bearer: String
        do {
            bearer = try await token()
        } catch {
            throw FoodLookupError.signedOut
        }
        var request = URLRequest(url: server.appending(path: "web/food"))
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .timedOut].contains(error.code) {
            throw FoodLookupError.offline
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw FoodLookupError.unavailable
        }
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200:
            guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else { throw FoodLookupError.unavailable }
            return answer.foods.filter { !$0.per100g.isEmpty && $0.source != .custom }
        case 401: throw FoodLookupError.signedOut
        case 429: throw FoodLookupError.limitReached
        default: throw FoodLookupError.unavailable
        }
    }
}

import Foundation

/// Bluesky requests are direct. A redirect never gets a second request from this client.
final class BlueskyNoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

enum BlueskyHTTP {
    typealias Load = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config, delegate: BlueskyNoRedirect(), delegateQueue: nil)
    }()

    static func load(_ request: URLRequest, using session: URLSession = BlueskyHTTP.session) async throws -> (Data, URLResponse) {
        try await session.data(for: request, delegate: BlueskyNoRedirect())
    }
}

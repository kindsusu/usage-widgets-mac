import Foundation

/// Minimal HTTP transport. Injectable so tests run without network.
protocol ClaudeHTTPClient: Sendable {
    func get(_ url: URL, headers: [String: String]) async throws -> (Data, HTTPURLResponse)
    /// POST with a body the caller owns (and zeroes afterwards). The token endpoint uses this.
    func post(_ url: URL, headers: [String: String], body: Data, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse)
}

/// URLSession on an ephemeral configuration: no disk cache, no cookies, no credential storage,
/// so the bearer token, refresh token and responses never touch disk.
final class URLSessionClaudeHTTPClient: ClaudeHTTPClient, @unchecked Sendable {
    private let session: URLSession
    private let timeout: TimeInterval

    init(timeout: TimeInterval = 15) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = max(timeout, 30)
        config.timeoutIntervalForResource = max(timeout, 30)
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        self.session = URLSession(configuration: config)
        self.timeout = timeout
    }

    func get(_ url: URL, headers: [String: String]) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "GET"
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        return try await send(request)
    }

    func post(_ url: URL, headers: [String: String], body: Data, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "POST"
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        request.httpBody = body
        return try await send(request)
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}

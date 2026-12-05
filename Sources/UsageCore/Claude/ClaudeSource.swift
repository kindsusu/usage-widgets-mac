import Foundation

/// Reads Claude usage with the Claude Code OAuth token from the macOS Keychain. When the token is about
/// to expire (or the usage API rejects it) `ClaudeTokenRefresher` refreshes it and writes the rotated tokens
/// back into the same Keychain item, the way the Claude Code CLI does. Never logs or stores tokens elsewhere.
public final class ClaudeSource: UsageSource, @unchecked Sendable {
    public let kind: AppKind = .claude

    static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    static let profileURL = URL(string: "https://api.anthropic.com/api/oauth/profile")!
    static let planRefreshInterval: TimeInterval = 6 * 3600
    /// After a failed profile read, try again after this long (or sooner if the window set changes).
    static let planRetryAfterFailure: TimeInterval = 30 * 60
    /// While no CLI login exists, look again this often so a fresh login shows up by itself.
    /// This check reads only the Keychain (no API call), but it still uses the same 180 s as
    /// polling so no path can call more often than the 429 budget (≈30/h measured on Windows).
    /// A denied Keychain prompt stops this.
    static let loginWaitInterval: TimeInterval = RefreshPolicy.interval

    private let refresher: ClaudeTokenRefresher
    private let http: ClaudeHTTPClient
    private let now: @Sendable () -> Date

    private let lock = NSLock()
    private var plan: String?
    /// When the profile should next be read. nil = never read yet.
    private var planDueAt: Date?
    private var lastWindowIDs: Set<String>?

    public convenience init() {
        self.init(credentials: SecurityCLICredentialReader(), http: URLSessionClaudeHTTPClient(),
                  locks: DirectoryLocks(), now: { Date() }, sleep: ClaudeTokenRefresher.realSleep)
    }

    init(credentials: ClaudeCredentialStore, http: ClaudeHTTPClient, locks: ClaudeLocking,
         now: @escaping @Sendable () -> Date, sleep: @escaping ClaudeTokenRefresher.Sleeper) {
        self.refresher = ClaudeTokenRefresher(store: credentials, http: http, locks: locks, now: now, sleep: sleep)
        self.http = http
        self.now = now
    }

    public func setupRetryDelay(for message: String) -> TimeInterval? {
        message == ClaudeMessages.loginWithCLI ? Self.loginWaitInterval : nil
    }

    public func fetch() async throws -> UsageSnapshot {
        var token = try await refresher.accessToken()
        let windows: [UsageWindow], extras: [String]
        do {
            (windows, extras) = try await fetchUsage(headers: Self.headers(token: token))
        } catch UsageError.needsLogin {
            // 401/403: refresh once (or pick up a token the CLI already rotated) and retry once.
            token = try await refresher.accessToken(rejected: token)
            (windows, extras) = try await fetchUsage(headers: Self.headers(token: token))
        }
        let headers = Self.headers(token: token)

        let ids = Set(windows.map(\.id))
        let current = now()
        let needsPlan: Bool = lock.withLock {
            let changed = lastWindowIDs != nil && lastWindowIDs != ids
            lastWindowIDs = ids
            return changed || planDueAt.map { current >= $0 } ?? true
        }
        if needsPlan {
            let label = await fetchPlan(headers: headers)
            lock.withLock {
                if let label {
                    plan = label
                    planDueAt = current.addingTimeInterval(Self.planRefreshInterval)
                } else {
                    planDueAt = current.addingTimeInterval(Self.planRetryAfterFailure)
                }
            }
        }
        let planNow = lock.withLock { plan }
        return UsageSnapshot(plan: planNow, windows: windows, extras: extras, fetchedAt: current)
    }

    // MARK: - Steps

    static func headers(token: String) -> [String: String] {
        [
            "Authorization": "Bearer \(token)",
            "anthropic-beta": "oauth-2025-04-20",
            "User-Agent": "usage-widgets-mac",
            "Accept": "application/json",
        ]
    }

    static func usageError(for error: ClaudeKeychainError) -> UsageError {
        switch error {
        case .notFound: return .needsSetup(ClaudeMessages.loginWithCLI)
        case .accessDenied: return .needsSetup(ClaudeMessages.keychainDenied)
        case .timedOut: return .failed(ClaudeMessages.keychainTimeout)
        case .failed(let code): return .failed("\(ClaudeMessages.keychainUnreadable) (코드 \(code))")
        }
    }

    private func fetchUsage(headers: [String: String]) async throws -> ([UsageWindow], [String]) {
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await http.get(Self.usageURL, headers: headers)
        } catch {
            throw UsageError.failed(ClaudeMessages.network)
        }
        try Self.check(response)
        let parsed = try ClaudeParsing.usage(from: data)
        return (parsed.windows, parsed.extras)
    }

    static func check(_ response: HTTPURLResponse) throws {
        switch response.statusCode {
        case 200..<300: return
        case 401, 403: throw UsageError.needsLogin(ClaudeMessages.relogin)
        case 429:
            let header = response.value(forHTTPHeaderField: "Retry-After")
                .flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            throw UsageError.rateLimited(retryAfter: header.flatMap { $0 > 0 ? $0 : nil })
        default: throw UsageError.failed(ClaudeMessages.httpStatus(response.statusCode))
        }
    }

    /// Never throws: a profile failure must not fail the usage fetch.
    private func fetchPlan(headers: [String: String]) async -> String? {
        guard let (data, response) = try? await http.get(Self.profileURL, headers: headers),
              (200..<300).contains(response.statusCode) else { return nil }
        return ClaudeParsing.planLabel(fromProfile: data)
    }
}

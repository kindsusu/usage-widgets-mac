import Foundation
import CryptoKit

/// The three OAuth fields this app reads and, after a refresh, writes back.
/// Holds secrets: never log, print or put any of it into an error message.
struct OAuthTokenSet: Equatable, Sendable {
    var accessToken: String
    var refreshToken: String?
    /// Epoch milliseconds. nil = the item has no expiry (treated as valid).
    var expiresAt: Int64?

    /// True while the access token is good for more than `margin` seconds.
    func isValid(at now: Date, margin: TimeInterval) -> Bool {
        guard let expiresAt else { return true }
        return Double(expiresAt) > (now.timeIntervalSince1970 + margin) * 1000
    }
}

// MARK: - Locks shared with the Claude Code CLI

/// Directory locks the Claude Code CLI uses (proper-lockfile style: acquire = `mkdir` succeeds).
enum ClaudeLockKind: Sendable {
    /// `<configDir>/.oauth_refresh.lock`, held around the token POST. Stale after 60 s.
    case refresh
    /// `<configDir>/.storage-write.lock`, held around the Keychain write. Stale after 15 s.
    case storageWrite

    var directoryName: String { self == .refresh ? ".oauth_refresh.lock" : ".storage-write.lock" }
    var staleAfter: TimeInterval { self == .refresh ? 60 : 15 }
}

/// Injectable so tests never create lock directories.
protocol ClaudeLocking: Sendable {
    /// One non-blocking attempt. true = acquired (the caller must `release`).
    func tryAcquire(_ kind: ClaudeLockKind) -> Bool
    /// Keeps a held lock fresh (the CLI touches its mtime while holding it).
    func touch(_ kind: ClaudeLockKind)
    func release(_ kind: ClaudeLockKind)
}

/// The real locks in `$CLAUDE_CONFIG_DIR` or `~/.claude`. Creates nothing but the lock directories
/// and never touches `.oauth_refresh.lock.owner`.
struct DirectoryLocks: ClaudeLocking {
    var configDir: URL

    init(configDir: URL = DirectoryLocks.defaultConfigDir()) { self.configDir = configDir }

    static func defaultConfigDir() -> URL {
        if let dir = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: (dir as NSString).expandingTildeInPath)
        }
        return URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude")
    }

    private func path(_ kind: ClaudeLockKind) -> String { configDir.appendingPathComponent(kind.directoryName).path }

    func tryAcquire(_ kind: ClaudeLockKind) -> Bool {
        let p = path(kind)
        if mkdir(p, 0o777) == 0 { return true }
        let err = errno
        // No config directory means no CLI on this Mac to coordinate with; never create it.
        if err == ENOENT { return true }
        guard err == EEXIST else { return false }
        var st = stat()
        guard stat(p, &st) == 0 else { return mkdir(p, 0o777) == 0 }
        let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
        if Date().timeIntervalSince1970 - mtime < kind.staleAfter { return false }
        // Stale: the holder died. Remove it and try exactly once more.
        _ = rmdir(p)
        return mkdir(p, 0o777) == 0
    }

    func touch(_ kind: ClaudeLockKind) { _ = utimes(path(kind), nil) }

    func release(_ kind: ClaudeLockKind) { _ = rmdir(path(kind)) }
}

// MARK: - Pure logic

enum ClaudeTokenLogic {
    /// Whether a set this process minted but failed to save should be used instead of the Keychain's.
    /// The Keychain wins when there is no pending set, when it holds the same refresh token, or when it
    /// holds a different one that expires no earlier (a re-login or the CLI wrote something newer).
    static func pendingWins(keychain: OAuthTokenSet, pending: OAuthTokenSet?) -> Bool {
        guard let pending else { return false }
        if keychain.refreshToken == pending.refreshToken { return false }
        return (keychain.expiresAt ?? 0) < (pending.expiresAt ?? 0)
    }

    static func pickEffective(keychain: OAuthTokenSet, pending: OAuthTokenSet?) -> OAuthTokenSet {
        if pendingWins(keychain: keychain, pending: pending), let pending { return pending }
        return keychain
    }

    enum MergeResult: Equatable {
        case merged(Data)
        /// The item has no `claudeAiOauth` (logged out): do not write.
        case noLogin
        case unreadable
    }

    /// Replaces only `claudeAiOauth.accessToken/refreshToken/expiresAt`; every other key and sub-key is kept.
    static func merge(item: Data, with set: OAuthTokenSet) -> MergeResult {
        guard var root = (try? JSONSerialization.jsonObject(with: item)) as? [String: Any] else { return .unreadable }
        guard var oauth = root["claudeAiOauth"] as? [String: Any] else { return .noLogin }
        oauth["accessToken"] = set.accessToken
        if let refresh = set.refreshToken { oauth["refreshToken"] = refresh }
        if let expires = set.expiresAt { oauth["expiresAt"] = NSNumber(value: expires) }
        root["claudeAiOauth"] = oauth
        guard JSONSerialization.isValidJSONObject(root),
              let data = try? JSONSerialization.data(withJSONObject: root, options: [.withoutEscapingSlashes])
        else { return .unreadable }
        return .merged(data)
    }

    /// Token endpoint response → new set. A missing `refresh_token` keeps the old one; a present one
    /// replaces it (rotation: the old one is dead from now on).
    static func tokenSet(fromRefreshResponse data: Data, previousRefreshToken: String, now: Date) -> OAuthTokenSet? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let access = root["access_token"] as? String, !access.isEmpty else { return nil }
        let rotated = (root["refresh_token"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let expiresIn = ClaudeParsing.number(root["expires_in"]).flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
            ?? ClaudeTokenRefresher.defaultExpiresIn
        let nowMs = Int64((now.timeIntervalSince1970 * 1000).rounded())
        return OAuthTokenSet(accessToken: access, refreshToken: rotated ?? previousRefreshToken,
                             expiresAt: nowMs + Int64(expiresIn * 1000))
    }

    static func digest(_ token: String) -> Data { Data(SHA256.hash(data: Data(token.utf8))) }

    static func retryAfter(_ response: HTTPURLResponse) -> TimeInterval? {
        response.value(forHTTPHeaderField: "Retry-After")
            .flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            .flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
    }
}

// MARK: - Refresher

/// Keeps the Claude Code OAuth access token usable: refreshes it shortly before it expires (or after the
/// usage API rejects it) and writes rotated tokens back into the same Keychain item through
/// `/usr/bin/security`, cooperating with the Claude Code CLI's locks. One refresh at a time per process.
final class ClaudeTokenRefresher: @unchecked Sendable {
    static let tokenURL = URL(string: "https://platform.claude.com/v1/oauth/token")!
    /// Public client id shared by every Claude Code install.
    static let clientID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
    /// Refresh when the token has this long or less left. Later than the CLI on purpose, to reduce races.
    static let refreshMargin: TimeInterval = 60
    static let defaultExpiresIn: TimeInterval = 28800
    static let rejectionGrace: TimeInterval = 5
    static let minimumBackoff: TimeInterval = 900
    static let requestTimeout: TimeInterval = 30
    static let writeLockAttempts = 15
    static let writeLockPoll: TimeInterval = 0.2

    typealias Sleeper = @Sendable (TimeInterval) async -> Void
    static let realSleep: Sleeper = { seconds in
        try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
    }

    private let store: ClaudeCredentialStore
    private let http: ClaudeHTTPClient
    private let locks: ClaudeLocking
    private let now: @Sendable () -> Date
    private let sleep: Sleeper
    private let gate = AsyncGate()

    private let state = NSLock()
    /// A set this process minted but could not save yet. Re-saved on every fetch until a save lands.
    private var pending: OAuthTokenSet?
    /// SHA-256 of a refresh token the server rejected. Never the token itself.
    private var deadGrant: Data?
    /// No token POST before this (after 429 / 5xx).
    private var backoffUntil: Date?

    init(store: ClaudeCredentialStore, http: ClaudeHTTPClient, locks: ClaudeLocking,
         now: @escaping @Sendable () -> Date, sleep: @escaping Sleeper) {
        self.store = store; self.http = http; self.locks = locks; self.now = now; self.sleep = sleep
    }

    // Test hooks.
    var pendingForTesting: OAuthTokenSet? { state.withLock { pending } }
    var hasDeadGrantForTesting: Bool { state.withLock { deadGrant != nil } }

    /// A usable access token. With `rejected` (the usage API answered 401/403 for it), returns a different
    /// token: one already in the Keychain, or a freshly refreshed one.
    func accessToken(rejected: String? = nil) async throws -> String {
        await gate.enter()
        do {
            let token = try await serialized(rejected: rejected)
            await gate.leave()
            return token
        } catch {
            await gate.leave()
            throw error
        }
    }

    private enum Outcome { case token(String), rejected(String) }

    private func serialized(rejected: String?) async throws -> String {
        var current = try await effectiveSet(resavePending: true)
        if let token = usable(current, rejected: rejected) { return token }

        switch try await refresh(from: current, rejected: rejected) {
        case .token(let token):
            return token
        case .rejected(let dead):
            // The CLI may have rotated the grant moments ago, or the user re-logged in: look again.
            await sleep(Self.rejectionGrace)
            current = try await effectiveSet(resavePending: false)
            guard let grant = current.refreshToken, grant != dead else {
                throw UsageError.needsLogin(ClaudeMessages.loginExpired)
            }
            if let token = usable(current, rejected: rejected) { return token }
            if case .token(let token) = try await refresh(from: current, rejected: rejected) { return token }
            throw UsageError.needsLogin(ClaudeMessages.loginExpired)
        }
    }

    private func usable(_ set: OAuthTokenSet, rejected: String?) -> String? {
        guard set.accessToken != rejected, set.isValid(at: now(), margin: Self.refreshMargin) else { return nil }
        return set.accessToken
    }

    /// Keychain set merged with this process's pending set; updates pending and dead-grant state.
    private func effectiveSet(resavePending: Bool) async throws -> OAuthTokenSet {
        let disk: OAuthTokenSet
        do {
            disk = try await readKeychainSet()
        } catch UsageError.needsSetup(let message) where message == ClaudeMessages.loginWithCLI {
            // Item gone or logged out: a pending set must not resurrect the login.
            state.withLock { pending = nil }
            throw UsageError.needsSetup(message)
        }
        let (chosen, pendingToSave): (OAuthTokenSet, OAuthTokenSet?) = state.withLock {
            let wins = ClaudeTokenLogic.pendingWins(keychain: disk, pending: pending)
            if !wins { pending = nil }
            let chosen = ClaudeTokenLogic.pickEffective(keychain: disk, pending: pending)
            if let dead = deadGrant, chosen.refreshToken.map(ClaudeTokenLogic.digest) != dead {
                deadGrant = nil // a different grant (re-login or CLI rotation) clears the dead state
            }
            return (chosen, wins ? pending : nil)
        }
        if resavePending, let set = pendingToSave { _ = await save(set) }
        return chosen
    }

    private func refresh(from set: OAuthTokenSet, rejected: String?) async throws -> Outcome {
        guard let first = set.refreshToken else { throw UsageError.needsLogin(ClaudeMessages.loginExpired) }
        if isDead(first) { throw UsageError.needsLogin(ClaudeMessages.loginExpired) }
        if let until = state.withLock({ backoffUntil }), now() < until {
            throw UsageError.failed(ClaudeMessages.refreshBackoff(until.timeIntervalSince(now())))
        }

        // Someone else (the CLI) is refreshing: do not POST this round; the next poll re-reads the Keychain.
        guard locks.tryAcquire(.refresh) else { throw UsageError.failed(ClaudeMessages.refreshBusy) }
        defer { locks.release(.refresh) }

        // Re-read inside the critical section: the CLI may have just finished a refresh.
        let fresh = try await effectiveSet(resavePending: false)
        if let token = usable(fresh, rejected: rejected) { return .token(token) }
        guard let refreshToken = fresh.refreshToken, !isDead(refreshToken) else {
            throw UsageError.needsLogin(ClaudeMessages.loginExpired)
        }

        var body = (try? JSONSerialization.data(withJSONObject: [
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": Self.clientID,
        ])) ?? Data()
        defer { body.resetBytes(in: 0..<body.count) }
        let headers = [
            "Content-Type": "application/json",
            "Accept": "application/json",
            "User-Agent": "usage-widgets-mac",
        ]

        var data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await http.post(Self.tokenURL, headers: headers, body: body, timeout: Self.requestTimeout)
        } catch {
            throw UsageError.failed(ClaudeMessages.refreshNetwork)
        }
        defer { data.resetBytes(in: 0..<data.count) }

        switch response.statusCode {
        case 200..<300:
            guard let minted = ClaudeTokenLogic.tokenSet(fromRefreshResponse: data, previousRefreshToken: refreshToken, now: now()) else {
                throw UsageError.failed(ClaudeMessages.refreshBadResponse)
            }
            // The old refresh token may be dead now: keep the new set until it is safely stored.
            state.withLock { pending = minted; backoffUntil = nil }
            locks.touch(.refresh)
            _ = await save(minted)
            return .token(minted.accessToken)
        case 400, 401, 403:
            state.withLock { deadGrant = ClaudeTokenLogic.digest(refreshToken) }
            return .rejected(refreshToken)
        case 429, 500...599:
            let wait = max(ClaudeTokenLogic.retryAfter(response) ?? 0, Self.minimumBackoff)
            state.withLock { backoffUntil = now().addingTimeInterval(wait) }
            throw UsageError.failed(ClaudeMessages.refreshBackoff(wait))
        default:
            throw UsageError.failed(ClaudeMessages.refreshHTTP(response.statusCode))
        }
    }

    private func isDead(_ refreshToken: String) -> Bool {
        state.withLock { deadGrant.map { $0 == ClaudeTokenLogic.digest(refreshToken) } ?? false }
    }

    /// Writes `set` into the Keychain item under the CLI's write lock. true = stored and verified;
    /// pending is cleared then. On failure pending stays for the next fetch.
    @discardableResult
    private func save(_ set: OAuthTokenSet) async -> Bool {
        var acquired = false
        for attempt in 0..<Self.writeLockAttempts {
            if locks.tryAcquire(.storageWrite) { acquired = true; break }
            if attempt < Self.writeLockAttempts - 1 { await sleep(Self.writeLockPoll) }
        }
        guard acquired else { return false }
        defer { locks.release(.storageWrite) }

        let store = self.store
        let result: SaveResult = await offMain { Self.writeMerged(set, store: store) }
        switch result {
        case .saved:
            state.withLock { if pending == set { pending = nil } }
            return true
        case .loggedOut:
            state.withLock { if pending == set { pending = nil } }
            return false
        case .failed:
            return false
        }
    }

    private enum SaveResult { case saved, loggedOut, failed }

    /// Blocking: re-read the full item, merge, write through `security`, read back and verify.
    private static func writeMerged(_ set: OAuthTokenSet, store: ClaudeCredentialStore) -> SaveResult {
        guard var raw = try? store.readCredentials() else { return .failed }
        defer { raw.resetBytes(in: 0..<raw.count) }
        var merged: Data
        switch ClaudeTokenLogic.merge(item: raw, with: set) {
        case .merged(let data): merged = data
        case .noLogin: return .loggedOut
        case .unreadable: return .failed
        }
        defer { merged.resetBytes(in: 0..<merged.count) }
        let account = store.readAccount() ?? NSUserName()
        do { try store.writeCredentials(merged, account: account) } catch { return .failed }

        guard var back = try? store.readCredentials() else { return .failed }
        defer { back.resetBytes(in: 0..<back.count) }
        guard let stored = try? ClaudeParsing.tokenSet(fromCredentials: back),
              stored.refreshToken == set.refreshToken else { return .failed }
        return .saved
    }

    /// Keychain read off the cooperative pool (the `security` call can block on a user prompt).
    private func readKeychainSet() async throws -> OAuthTokenSet {
        let store = self.store
        let result: Result<OAuthTokenSet, UsageError> = await offMain {
            do {
                var raw = try store.readCredentials()
                defer { raw.resetBytes(in: 0..<raw.count) }
                return .success(try ClaudeParsing.tokenSet(fromCredentials: raw))
            } catch let e as ClaudeKeychainError {
                return .failure(ClaudeSource.usageError(for: e))
            } catch let e as UsageError {
                return .failure(e)
            } catch {
                return .failure(.failed(ClaudeMessages.keychainUnreadable))
            }
        }
        return try result.get()
    }

    private func offMain<T>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async { cont.resume(returning: work()) }
        }
    }
}

/// FIFO async mutex: one refresh at a time per process, held across awaits.
private actor AsyncGate {
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func enter() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func leave() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }
}

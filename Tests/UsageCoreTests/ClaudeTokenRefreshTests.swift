import Foundation
import Testing
@testable import UsageCore

// MARK: - Fakes (no Keychain, no network, no lock directories)

/// Locks held "by someone else" are listed in `heldByOthers`.
final class FakeLocks: ClaudeLocking, @unchecked Sendable {
    private let lock = NSLock()
    private var held: Set<String> = []
    private var _heldByOthers: Set<String> = []
    private var _acquired: [String] = []

    var heldByOthers: Set<ClaudeLockKind> {
        get { lock.withLock { Set(_heldByOthers.compactMap { $0 == "r" ? .refresh : .storageWrite }) } }
        set { lock.withLock { _heldByOthers = Set(newValue.map(Self.key)) } }
    }
    var acquired: [String] { lock.withLock { _acquired } }
    var currentlyHeld: Set<String> { lock.withLock { held } }

    private static func key(_ k: ClaudeLockKind) -> String { k == .refresh ? "r" : "w" }

    func tryAcquire(_ kind: ClaudeLockKind) -> Bool {
        lock.withLock {
            let k = Self.key(kind)
            guard !_heldByOthers.contains(k), !held.contains(k) else { return false }
            held.insert(k); _acquired.append(k)
            return true
        }
    }
    func touch(_ kind: ClaudeLockKind) {}
    func release(_ kind: ClaudeLockKind) { _ = lock.withLock { held.remove(Self.key(kind)) } }
}

/// In-memory Keychain item. Writes replace the item like `security add-generic-password -U` would.
private final class MemoryKeychain: ClaudeCredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var _item: Data?
    private var _writes: [(Data, String)] = []
    private var _failWrites = false

    init(_ json: String?) { _item = json.map { Data($0.utf8) } }

    var item: Data? { get { lock.withLock { _item } } set { lock.withLock { _item = newValue } } }
    var failWrites: Bool { get { lock.withLock { _failWrites } } set { lock.withLock { _failWrites = newValue } } }
    var writes: [(json: Data, account: String)] { lock.withLock { _writes.map { ($0.0, $0.1) } } }

    var stored: OAuthTokenSet? { item.flatMap { try? ClaudeParsing.tokenSet(fromCredentials: $0) } }
    var root: [String: Any]? { item.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } }

    func readCredentials() throws -> Data {
        guard let item else { throw ClaudeKeychainError.notFound }
        return item
    }
    func readAccount() -> String? { "susu" }
    func writeCredentials(_ json: Data, account: String) throws {
        try lock.withLock {
            if _failWrites { throw ClaudeKeychainError.failed(1) }
            _writes.append((Data(json), account))
            _item = Data(json)
        }
    }
}

private final class TokenHTTP: ClaudeHTTPClient, @unchecked Sendable {
    struct Reply { var status: Int; var body: String; var headers: [String: String] = [:] }
    private let lock = NSLock()
    /// Usage reply by the bearer token sent.
    var usage: (String) -> Reply = { _ in Reply(status: 200, body: TokenHTTP.usageBody) }
    /// Token endpoint replies, consumed in order; the last one repeats. nil entry = network error.
    var tokenReplies: [Reply?] = []
    private(set) var usageTokens: [String] = []
    private(set) var postBodies: [[String: Any]] = []
    private(set) var postHeaders: [[String: String]] = []
    private(set) var postURLs: [URL] = []

    static let usageBody = #"{"five_hour": {"utilization": 30}, "seven_day": {"utilization": 10}}"#

    var posts: Int { lock.withLock { postBodies.count } }
    var usageCalls: Int { lock.withLock { usageTokens.count } }

    func get(_ url: URL, headers: [String: String]) async throws -> (Data, HTTPURLResponse) {
        let token = String((headers["Authorization"] ?? "").dropFirst("Bearer ".count))
        let reply: Reply
        if url == ClaudeSource.usageURL {
            reply = lock.withLock { usageTokens.append(token); return usage(token) }
        } else {
            reply = Reply(status: 404, body: "")
        }
        return (Data(reply.body.utf8), HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: nil, headerFields: reply.headers)!)
    }

    func post(_ url: URL, headers: [String: String], body: Data, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse) {
        let reply: Reply? = lock.withLock {
            postURLs.append(url)
            postHeaders.append(headers)
            postBodies.append((try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:])
            if tokenReplies.count > 1 { return tokenReplies.removeFirst() }
            return tokenReplies.first ?? nil
        }
        guard let reply else { throw URLError(.notConnectedToInternet) }
        #expect(timeout == 30)
        return (Data(reply.body.utf8), HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: nil, headerFields: reply.headers)!)
    }
}

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var _date = Date(timeIntervalSince1970: 1_800_000_000)
    var date: Date { get { lock.withLock { _date } } set { lock.withLock { _date = newValue } } }
    var ms: Int64 { Int64(date.timeIntervalSince1970 * 1000) }
}

private final class Sleeper: @unchecked Sendable {
    private let lock = NSLock()
    private var _slept: [TimeInterval] = []
    var onSleep: ((TimeInterval) -> Void)?
    var slept: [TimeInterval] { lock.withLock { _slept } }
    func sleep(_ s: TimeInterval) {
        lock.withLock { _slept.append(s) }
        onSleep?(s)
    }
}

private func item(access: String, refresh: String, expiresAt: Int64) -> String {
    """
    {"claudeAiOauth":{"accessToken":"\(access)","refreshToken":"\(refresh)","expiresAt":\(expiresAt),\
    "scopes":["user:inference","user:profile"],"subscriptionType":"max","rateLimitTier":"default_claude_max_5x"},\
    "mcpOAuth":{"srv|1":{"accessToken":"m","expiresAt":0,"nested":{"k":[1,2,{"z":true}],"u":"é/ü"}}},\
    "trustedDeviceToken":"tdt","futureKey":{"x":1.5,"n":null}}
    """
}

private func tokenReply(access: String, refresh: String?, expiresIn: Int? = 28800) -> TokenHTTP.Reply {
    var fields = ["\"access_token\":\"\(access)\"", "\"token_type\":\"Bearer\""]
    if let refresh { fields.append("\"refresh_token\":\"\(refresh)\"") }
    if let expiresIn { fields.append("\"expires_in\":\(expiresIn)") }
    return .init(status: 200, body: "{" + fields.joined(separator: ",") + "}")
}

private struct Rig {
    let keychain: MemoryKeychain
    let http = TokenHTTP()
    let locks = FakeLocks()
    let clock = TestClock()
    let sleeper = Sleeper()
    let source: ClaudeSource

    /// Keychain starts with access "a1" / refresh "r1" expiring `expiresIn` seconds from the clock.
    init(expiresIn: TimeInterval = -10) {
        let clock = self.clock
        keychain = MemoryKeychain(item(access: "a1", refresh: "r1",
                                       expiresAt: Int64((clock.date.timeIntervalSince1970 + expiresIn) * 1000)))
        let sleeper = self.sleeper
        source = ClaudeSource(credentials: keychain, http: http, locks: locks,
                              now: { clock.date }, sleep: { sleeper.sleep($0) })
    }
}

// MARK: - Pure logic

@Suite("Claude token refresh: pure logic")
struct ClaudeTokenLogicTests {
    private func set(_ rt: String, _ exp: Int64) -> OAuthTokenSet {
        OAuthTokenSet(accessToken: "a-" + rt, refreshToken: rt, expiresAt: exp)
    }

    @Test func pickEffectiveMirrorsWindowsWidget() {
        let disk = set("r1", 100), pending = set("r2", 200)
        #expect(ClaudeTokenLogic.pickEffective(keychain: disk, pending: pending) == pending)
        #expect(ClaudeTokenLogic.pickEffective(keychain: disk, pending: nil) == disk)
        // Same refresh token on disk: the Keychain wins.
        let sameRT = set("r2", 150)
        #expect(ClaudeTokenLogic.pickEffective(keychain: sameRT, pending: pending) == sameRT)
        // Re-login wrote a newer grant.
        let relogin = set("r3", 300)
        #expect(ClaudeTokenLogic.pickEffective(keychain: relogin, pending: pending) == relogin)
        // Equal expiry: the Keychain wins.
        let tie = set("r4", 200)
        #expect(ClaudeTokenLogic.pickEffective(keychain: tie, pending: pending) == tie)
    }

    @Test func mergeReplacesOnlyTheThreeFields() throws {
        let original = Data(item(access: "a1", refresh: "r1", expiresAt: 5).utf8)
        let new = OAuthTokenSet(accessToken: "a2", refreshToken: "r2", expiresAt: 1_800_028_800_000)
        guard case .merged(let merged) = ClaudeTokenLogic.merge(item: original, with: new) else {
            Issue.record("expected merge"); return
        }
        let before = try #require(try JSONSerialization.jsonObject(with: original) as? [String: Any])
        let after = try #require(try JSONSerialization.jsonObject(with: merged) as? [String: Any])
        #expect(Set(after.keys) == Set(before.keys))
        for key in ["mcpOAuth", "trustedDeviceToken", "futureKey"] {
            #expect((after[key] as AnyObject).isEqual(before[key]), "\(key) changed")
        }
        let oauthBefore = try #require(before["claudeAiOauth"] as? [String: Any])
        let oauthAfter = try #require(after["claudeAiOauth"] as? [String: Any])
        #expect(Set(oauthAfter.keys) == Set(oauthBefore.keys))
        for key in ["scopes", "subscriptionType", "rateLimitTier"] {
            #expect((oauthAfter[key] as AnyObject).isEqual(oauthBefore[key]), "\(key) changed")
        }
        #expect(oauthAfter["accessToken"] as? String == "a2")
        #expect(oauthAfter["refreshToken"] as? String == "r2")
        #expect((oauthAfter["expiresAt"] as? NSNumber)?.int64Value == 1_800_028_800_000)
        #expect(String(decoding: merged, as: UTF8.self).contains("\"expiresAt\":1800028800000"))
    }

    @Test func mergeRefusesWithoutLoginOrJSON() {
        let new = OAuthTokenSet(accessToken: "a", refreshToken: "r", expiresAt: 1)
        #expect(ClaudeTokenLogic.merge(item: Data(#"{"mcpOAuth":{}}"#.utf8), with: new) == .noLogin)
        #expect(ClaudeTokenLogic.merge(item: Data("nope".utf8), with: new) == .unreadable)
    }

    @Test func refreshResponseParsing() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let rotated = ClaudeTokenLogic.tokenSet(fromRefreshResponse: Data(#"{"access_token":"a2","refresh_token":"r2","expires_in":3600}"#.utf8),
                                                previousRefreshToken: "r1", now: now)
        #expect(rotated == OAuthTokenSet(accessToken: "a2", refreshToken: "r2", expiresAt: 1_800_003_600_000))
        let kept = ClaudeTokenLogic.tokenSet(fromRefreshResponse: Data(#"{"access_token":"a2"}"#.utf8),
                                             previousRefreshToken: "r1", now: now)
        #expect(kept == OAuthTokenSet(accessToken: "a2", refreshToken: "r1", expiresAt: 1_800_028_800_000))
        #expect(ClaudeTokenLogic.tokenSet(fromRefreshResponse: Data(#"{"refresh_token":"r2"}"#.utf8), previousRefreshToken: "r1", now: now) == nil)
    }

    @Test func commandBuilderChoosesStdinOrArgvAtTheLimit() throws {
        let prefix = #"add-generic-password -U -a "susu" -s "Claude Code-credentials" -X ""#
        let overhead = prefix.utf16.count + 2 // closing quote + newline
        let fits = (SecurityWriteCommand.interactiveLineLimit - overhead) / 2
        let atLimit = Data(String(repeating: "A", count: fits).utf8)
        guard case .stdin(let line) = SecurityWriteCommand.make(account: "susu", service: "Claude Code-credentials", json: atLimit) else {
            Issue.record("expected stdin"); return
        }
        #expect(line.count <= 4032)
        let text = String(decoding: line, as: UTF8.self)
        #expect(text == prefix + String(repeating: "41", count: fits) + "\"\n")

        let over = Data(String(repeating: "A", count: fits + 1).utf8)
        guard case .argv(let args) = SecurityWriteCommand.make(account: "susu", service: "Claude Code-credentials", json: over) else {
            Issue.record("expected argv"); return
        }
        #expect(args == ["add-generic-password", "-U", "-a", "susu", "-s", "Claude Code-credentials", "-X",
                         String(repeating: "41", count: fits + 1)])
    }

    @Test func hexIsLowercaseUTF8AndEscapesNonASCII() {
        let json = Data(#"{"k":"/~Z"}"#.utf8)
        let hex = String(decoding: SecurityWriteCommand.hexBytes(ofCredentialJSON: json), as: UTF8.self)
        #expect(hex == json.map { String(format: "%02x", $0) }.joined())
        #expect(hex == hex.lowercased())
        // Like the CLI: non-ASCII becomes \uXXXX before hex encoding.
        let accented = SecurityWriteCommand.hexBytes(ofCredentialJSON: Data(#"{"u":"é"}"#.utf8))
        #expect(String(decoding: accented, as: UTF8.self) == Data("{\"u\":\"\\u00e9\"}".utf8).map { String(format: "%02x", $0) }.joined())
    }

    @Test func accountAttributeParsing() {
        let out = """
        keychain: "/Users/x/Library/Keychains/login.keychain-db"
        class: "genp"
        attributes:
            "acct"<blob>="susu"
            "svce"<blob>="Claude Code-credentials"
        """
        #expect(SecurityCLICredentialReader.account(fromAttributes: out) == "susu")
        #expect(SecurityCLICredentialReader.account(fromAttributes: #"    "acct"<blob>=0x6AC3A9  "j\303\251""#) == "jé")
        #expect(SecurityCLICredentialReader.account(fromAttributes: #"    "acct"<blob>=<NULL>"#) == nil)
    }

    @Test func lockKinds() {
        #expect(ClaudeLockKind.refresh.directoryName == ".oauth_refresh.lock")
        #expect(ClaudeLockKind.refresh.staleAfter == 60)
        #expect(ClaudeLockKind.storageWrite.directoryName == ".storage-write.lock")
        #expect(ClaudeLockKind.storageWrite.staleAfter == 15)
    }

    @Test func directoryLocksInTempDir() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("uwm-lock-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let locks = DirectoryLocks(configDir: dir)
        let lockPath = dir.appendingPathComponent(".storage-write.lock").path
        #expect(locks.tryAcquire(.storageWrite))
        #expect(!locks.tryAcquire(.storageWrite)) // fresh: held
        // Stale (older than 15 s): taken over.
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-20)], ofItemAtPath: lockPath)
        #expect(locks.tryAcquire(.storageWrite))
        locks.release(.storageWrite)
        #expect(!FileManager.default.fileExists(atPath: lockPath))
        // Missing config directory: never created, nothing to coordinate with.
        let missing = DirectoryLocks(configDir: dir.appendingPathComponent("absent"))
        #expect(missing.tryAcquire(.refresh))
        missing.release(.refresh)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("absent").path))
    }
}

// MARK: - Refresh flow through ClaudeSource

@Suite("Claude token refresh: flow")
struct ClaudeTokenRefreshFlowTests {
    @Test func validTokenNeverPosts() async throws {
        let rig = Rig(expiresIn: 3600)
        _ = try await rig.source.fetch()
        _ = try await rig.source.fetch()
        #expect(rig.http.posts == 0)
        #expect(rig.keychain.writes.isEmpty)
        #expect(rig.http.usageTokens == ["a1", "a1"])
        #expect(rig.locks.acquired.isEmpty)
    }

    @Test func successfulRotationWritesNewRefreshToken() async throws {
        let rig = Rig(expiresIn: 30) // within the 60 s margin
        rig.http.tokenReplies = [tokenReply(access: "a2", refresh: "r2", expiresIn: 3600)]
        let snap = try await rig.source.fetch()
        #expect(snap.windows.map(\.id) == ["5h", "weekly"])

        #expect(rig.http.posts == 1)
        #expect(rig.http.postURLs.first?.absoluteString == "https://platform.claude.com/v1/oauth/token")
        let body = try #require(rig.http.postBodies.first)
        #expect(body["grant_type"] as? String == "refresh_token")
        #expect(body["refresh_token"] as? String == "r1")
        #expect(body["client_id"] as? String == "9d1c250a-e61b-44d9-88ed-5944d1962f5e")
        let headers = try #require(rig.http.postHeaders.first)
        #expect(headers["Content-Type"] == "application/json" && headers["Accept"] == "application/json")
        #expect(headers["User-Agent"] == "usage-widgets-mac")

        #expect(rig.http.usageTokens == ["a2"])
        #expect(rig.keychain.writes.count == 1)
        #expect(rig.keychain.writes.first?.account == "susu")
        #expect(rig.keychain.stored == OAuthTokenSet(accessToken: "a2", refreshToken: "r2", expiresAt: rig.clock.ms + 3_600_000))
        let root = try #require(rig.keychain.root)
        #expect(root["trustedDeviceToken"] as? String == "tdt")
        #expect(root["mcpOAuth"] != nil && root["futureKey"] != nil)
        #expect((root["claudeAiOauth"] as? [String: Any])?["subscriptionType"] as? String == "max")
        #expect(rig.locks.acquired == ["r", "w"])
        #expect(rig.locks.currentlyHeld.isEmpty)

        // Next poll: valid token, no POST.
        _ = try await rig.source.fetch()
        #expect(rig.http.posts == 1)
    }

    @Test func noRotationKeepsOldRefreshToken() async throws {
        let rig = Rig()
        rig.http.tokenReplies = [tokenReply(access: "a2", refresh: nil, expiresIn: nil)]
        _ = try await rig.source.fetch()
        #expect(rig.keychain.stored == OAuthTokenSet(accessToken: "a2", refreshToken: "r1", expiresAt: rig.clock.ms + 28_800_000))
    }

    @Test func saveFailureKeepsPendingAndRetriesSave() async throws {
        let rig = Rig()
        rig.keychain.failWrites = true
        rig.http.tokenReplies = [tokenReply(access: "a2", refresh: "r2", expiresIn: 3600)]
        _ = try await rig.source.fetch()
        #expect(rig.http.posts == 1)
        #expect(rig.keychain.stored?.refreshToken == "r1")

        // Next fetch: pending (r2) beats the Keychain (r1, older expiry); no POST, save retried.
        rig.clock.date += 180
        _ = try await rig.source.fetch()
        #expect(rig.http.posts == 1)
        #expect(rig.http.usageTokens == ["a2", "a2"])
        #expect(rig.keychain.stored?.refreshToken == "r1")

        // The write works again: the pending set lands and the item now holds r2.
        rig.keychain.failWrites = false
        rig.clock.date += 180
        _ = try await rig.source.fetch()
        #expect(rig.http.posts == 1)
        #expect(rig.keychain.stored?.refreshToken == "r2")
        #expect(rig.keychain.writes.count == 1)
    }

    @Test func writeLockHeldKeepsPending() async throws {
        let rig = Rig()
        rig.locks.heldByOthers = [.storageWrite]
        rig.http.tokenReplies = [tokenReply(access: "a2", refresh: "r2", expiresIn: 3600)]
        _ = try await rig.source.fetch()
        #expect(rig.keychain.writes.isEmpty)
        #expect(rig.sleeper.slept.count == ClaudeTokenRefresher.writeLockAttempts - 1)
        #expect(rig.sleeper.slept.reduce(0, +) <= 3.0)

        rig.locks.heldByOthers = []
        _ = try await rig.source.fetch()
        #expect(rig.keychain.stored?.refreshToken == "r2")
        #expect(rig.http.posts == 1)
    }

    @Test func pendingDroppedWhenLoggedOut() async throws {
        let rig = Rig()
        rig.keychain.failWrites = true
        rig.http.tokenReplies = [tokenReply(access: "a2", refresh: "r2", expiresIn: 3600)]
        _ = try await rig.source.fetch()
        rig.keychain.item = Data(#"{"mcpOAuth":{}}"#.utf8)
        await #expect(throws: UsageError.needsSetup(ClaudeMessages.loginWithCLI)) { try await rig.source.fetch() }
        rig.keychain.failWrites = false
        await #expect(throws: UsageError.needsSetup(ClaudeMessages.loginWithCLI)) { try await rig.source.fetch() }
        #expect(rig.keychain.writes.isEmpty)
    }

    @Test func rejectedGrantNeedsLoginAndNeverPostsAgain() async throws {
        let rig = Rig()
        rig.http.tokenReplies = [.init(status: 400, body: #"{"error":"invalid_grant"}"#)]
        await #expect(throws: UsageError.needsLogin("Claude 로그인이 만료됐습니다. 터미널에서 claude auth login")) {
            try await rig.source.fetch()
        }
        #expect(rig.sleeper.slept == [5])
        #expect(rig.http.posts == 1)
        #expect(rig.http.usageCalls == 0)

        rig.clock.date += 180
        await #expect(throws: UsageError.needsLogin(ClaudeMessages.loginExpired)) { try await rig.source.fetch() }
        #expect(rig.http.posts == 1)

        // Re-login writes a new grant: the dead state clears by itself.
        rig.keychain.item = Data(item(access: "a9", refresh: "r9", expiresAt: rig.clock.ms + 3_600_000).utf8)
        _ = try await rig.source.fetch()
        #expect(rig.http.usageTokens.last == "a9")
        #expect(rig.http.posts == 1)
    }

    @Test func rejectionThenCLIRotationDuringGraceSucceeds() async throws {
        for status in [400, 401, 403] {
            let rig = Rig()
            rig.http.tokenReplies = [.init(status: status, body: "{}")]
            let keychain = rig.keychain, clock = rig.clock
            rig.sleeper.onSleep = { seconds in
                if seconds == 5 {
                    keychain.item = Data(item(access: "a3", refresh: "r3", expiresAt: clock.ms + 3_600_000).utf8)
                }
            }
            _ = try await rig.source.fetch()
            #expect(rig.http.posts == 1)
            #expect(rig.http.usageTokens == ["a3"])
        }
    }

    @Test func rejectionThenExpiredRotatedGrantRefreshesWithIt() async throws {
        let rig = Rig()
        rig.http.tokenReplies = [.init(status: 400, body: "{}"), tokenReply(access: "a4", refresh: "r4", expiresIn: 3600)]
        let keychain = rig.keychain, clock = rig.clock
        rig.sleeper.onSleep = { seconds in
            if seconds == 5 {
                keychain.item = Data(item(access: "a3", refresh: "r3", expiresAt: clock.ms - 1).utf8)
            }
        }
        _ = try await rig.source.fetch()
        #expect(rig.http.postBodies.map { $0["refresh_token"] as? String } == ["r1", "r3"])
        #expect(rig.http.usageTokens == ["a4"])
        #expect(rig.keychain.stored?.refreshToken == "r4")
    }

    @Test func refreshLockHeldMeansNoPost() async throws {
        let rig = Rig()
        rig.locks.heldByOthers = [.refresh]
        rig.http.tokenReplies = [tokenReply(access: "a2", refresh: "r2")]
        await #expect(throws: UsageError.failed(ClaudeMessages.refreshBusy)) { try await rig.source.fetch() }
        #expect(rig.http.posts == 0)

        // The CLI finished and wrote a fresh token: picked up without any POST.
        rig.keychain.item = Data(item(access: "a5", refresh: "r5", expiresAt: rig.clock.ms + 3_600_000).utf8)
        _ = try await rig.source.fetch()
        #expect(rig.http.posts == 0)
        #expect(rig.http.usageTokens == ["a5"])
    }

    @Test func tokenWrittenByCLIInsideCriticalSectionSkipsPost() async throws {
        // Simulates the CLI writing right before we take the lock: re-read under the lock wins.
        final class RacingKeychain: ClaudeCredentialStore, @unchecked Sendable {
            let base: MemoryKeychain
            let fresh: Data
            private let lock = NSLock()
            private var reads = 0
            init(base: MemoryKeychain, fresh: Data) { self.base = base; self.fresh = fresh }
            func readCredentials() throws -> Data {
                let n = lock.withLock { reads += 1; return reads }
                return n >= 2 ? fresh : try base.readCredentials()
            }
            func readAccount() -> String? { "susu" }
            func writeCredentials(_ json: Data, account: String) throws { try base.writeCredentials(json, account: account) }
        }
        let rig = Rig()
        let racing = RacingKeychain(base: rig.keychain,
                                    fresh: Data(item(access: "a6", refresh: "r6", expiresAt: rig.clock.ms + 3_600_000).utf8))
        let clock = rig.clock
        let source = ClaudeSource(credentials: racing, http: rig.http, locks: rig.locks, now: { clock.date }, sleep: { _ in })
        _ = try await source.fetch()
        #expect(rig.http.posts == 0)
        #expect(rig.http.usageTokens == ["a6"])
        #expect(rig.locks.acquired == ["r"])
    }

    @Test func rateLimitBacksOffAtLeastFifteenMinutes() async throws {
        for status in [429, 503] {
            let rig = Rig()
            rig.http.tokenReplies = [.init(status: status, body: "", headers: ["Retry-After": "60"]),
                                     tokenReply(access: "a2", refresh: "r2", expiresIn: 3600)]
            do {
                _ = try await rig.source.fetch()
                Issue.record("expected failure")
            } catch let UsageError.failed(message) {
                #expect(message.hasPrefix("토큰 갱신을 잠시 미룹니다"))
                #expect(message.contains("15분"))
            }
            #expect(rig.http.posts == 1)

            rig.clock.date += 600
            await #expect(throws: UsageError.self) { try await rig.source.fetch() }
            #expect(rig.http.posts == 1)

            rig.clock.date += 301
            _ = try await rig.source.fetch()
            #expect(rig.http.posts == 2)
            #expect(rig.http.usageTokens == ["a2"])
        }
    }

    @Test func longRetryAfterIsHonoured() async throws {
        let rig = Rig()
        rig.http.tokenReplies = [.init(status: 429, body: "", headers: ["Retry-After": "1800"])]
        await #expect(throws: UsageError.self) { try await rig.source.fetch() }
        rig.clock.date += 1000
        await #expect(throws: UsageError.self) { try await rig.source.fetch() }
        #expect(rig.http.posts == 1)
    }

    @Test func networkErrorIsNeverNeedsLogin() async throws {
        let rig = Rig()
        rig.http.tokenReplies = [nil]
        for _ in 0..<3 {
            await #expect(throws: UsageError.failed(ClaudeMessages.refreshNetwork)) { try await rig.source.fetch() }
            rig.clock.date += 180
        }
        #expect(rig.http.posts == 3) // transient: tried again each poll, no backoff, no dead grant
        #expect(rig.sleeper.slept.isEmpty)
    }

    @Test func badSuccessBodyIsTransient() async {
        let rig = Rig()
        rig.http.tokenReplies = [.init(status: 200, body: "<html>")]
        await #expect(throws: UsageError.failed(ClaudeMessages.refreshBadResponse)) { try await rig.source.fetch() }
    }

    @Test func usage401RefreshesOnceAndRetriesOnce() async throws {
        let rig = Rig(expiresIn: 3600) // looks valid, but the server revoked it
        rig.http.usage = { token in token == "a1" ? .init(status: 401, body: "{}") : .init(status: 200, body: TokenHTTP.usageBody) }
        rig.http.tokenReplies = [tokenReply(access: "a2", refresh: "r2", expiresIn: 3600)]
        let snap = try await rig.source.fetch()
        #expect(snap.windows.count == 2)
        #expect(rig.http.posts == 1)
        #expect(rig.http.usageTokens == ["a1", "a2"])
        #expect(rig.keychain.stored?.refreshToken == "r2")
    }

    @Test func usage401TwiceIsNeedsLogin() async {
        let rig = Rig(expiresIn: 3600)
        rig.http.usage = { _ in .init(status: 403, body: "{}") }
        rig.http.tokenReplies = [tokenReply(access: "a2", refresh: "r2", expiresIn: 3600)]
        await #expect(throws: UsageError.needsLogin(ClaudeMessages.relogin)) { try await rig.source.fetch() }
        #expect(rig.http.posts == 1)
        #expect(rig.http.usageCalls == 2)
    }

    @Test func usage401WithTokenAlreadyRotatedByCLIUsesItWithoutPost() async throws {
        let rig = Rig(expiresIn: 3600)
        let keychain = rig.keychain, clock = rig.clock
        rig.http.usage = { token in
            if token == "a1" {
                // The CLI rotated between our read and the usage call.
                keychain.item = Data(item(access: "a7", refresh: "r7", expiresAt: clock.ms + 3_600_000).utf8)
                return .init(status: 401, body: "{}")
            }
            return .init(status: 200, body: TokenHTTP.usageBody)
        }
        _ = try await rig.source.fetch()
        #expect(rig.http.posts == 0)
        #expect(rig.http.usageTokens == ["a1", "a7"])
    }

    @Test func concurrentFetchesRefreshOnce() async throws {
        let rig = Rig()
        rig.http.tokenReplies = [tokenReply(access: "a2", refresh: "r2", expiresIn: 3600)]
        let source = rig.source
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<4 { group.addTask { _ = try await source.fetch() } }
            try await group.waitForAll()
        }
        #expect(rig.http.posts == 1)
        #expect(Set(rig.http.usageTokens) == ["a2"])
    }

    @Test func errorsNeverContainTokens() async {
        let rig = Rig()
        for reply in [TokenHTTP.Reply(status: 400, body: "r1 a1"), .init(status: 500, body: "r1"), .init(status: 200, body: "r1")] {
            rig.http.tokenReplies = [reply]
            do { _ = try await rig.source.fetch() } catch {
                let text = "\(error)"
                #expect(!text.contains("r1") && !text.contains("a1"))
            }
        }
    }
}

import Foundation
import Testing
@testable import UsageCore

// MARK: - Fakes (no Keychain, no network)

private struct FakeCredentials: ClaudeCredentialStore {
    var result: Result<String, ClaudeKeychainError>
    func readCredentials() throws -> Data {
        switch result {
        case .success(let s): return Data(s.utf8)
        case .failure(let e): throw e
        }
    }
    func readAccount() -> String? { nil }
    func writeCredentials(_ json: Data, account: String) throws { throw ClaudeKeychainError.failed(1) }
}

private final class FakeHTTP: ClaudeHTTPClient, @unchecked Sendable {
    struct Reply { var status: Int; var body: String; var headers: [String: String] = [:] }
    private let lock = NSLock()
    var usage: Reply
    var profile: Reply?
    private(set) var requests: [(URL, [String: String])] = []

    init(usage: Reply, profile: Reply? = nil) { self.usage = usage; self.profile = profile }

    var profileCalls: Int { lock.withLock { requests.filter { $0.0 == ClaudeSource.profileURL }.count } }

    func get(_ url: URL, headers: [String: String]) async throws -> (Data, HTTPURLResponse) {
        let reply: Reply? = lock.withLock {
            requests.append((url, headers))
            return url == ClaudeSource.usageURL ? usage : profile
        }
        guard let reply else { throw URLError(.notConnectedToInternet) }
        let resp = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: nil, headerFields: reply.headers)!
        return (Data(reply.body.utf8), resp)
    }

    /// The token endpoint is unreachable in these tests.
    func post(_ url: URL, headers: [String: String], body: Data, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { requests.append((url, headers)) }
        throw URLError(.notConnectedToInternet)
    }
}

private final class Clock: @unchecked Sendable {
    var date = Date(timeIntervalSince1970: 1_800_000_000)
}

private let fakeToken = "sk-ant-oat01-FAKE-TEST-TOKEN"
private func creds(expiresAt ms: Double? = 1_900_000_000_000, token: String = fakeToken, refresh: String? = "r") -> String {
    let exp = ms.map { ",\"expiresAt\":\($0)" } ?? ""
    let rt = refresh.map { ",\"refreshToken\":\"\($0)\"" } ?? ""
    return "{\"claudeAiOauth\":{\"accessToken\":\"\(token)\"\(rt)\(exp),\"scopes\":[]}}\n"
}
private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func usage(_ json: String) throws -> (windows: [UsageWindow], extras: [String]) {
    try ClaudeParsing.usage(from: Data(json.utf8))
}

// MARK: - Keychain item parsing

@Suite("Claude credentials parsing")
struct ClaudeCredentialTests {
    @Test func validTokenIsReturned() throws {
        let set = try ClaudeParsing.tokenSet(fromCredentials: Data(creds().utf8))
        #expect(set == OAuthTokenSet(accessToken: fakeToken, refreshToken: "r", expiresAt: 1_900_000_000_000))
        #expect(set.isValid(at: now, margin: 60))
    }

    @Test func missingExpiryIsNotTreatedAsExpired() throws {
        let set = try ClaudeParsing.tokenSet(fromCredentials: Data(creds(expiresAt: nil, refresh: nil).utf8))
        #expect(set.expiresAt == nil && set.refreshToken == nil)
        #expect(set.isValid(at: now, margin: 60))
    }

    @Test func expiryUsesSixtySecondMargin() throws {
        let soon = try ClaudeParsing.tokenSet(fromCredentials: Data(creds(expiresAt: (now.timeIntervalSince1970 + 60) * 1000).utf8))
        #expect(!soon.isValid(at: now, margin: 60))
        let later = try ClaudeParsing.tokenSet(fromCredentials: Data(creds(expiresAt: (now.timeIntervalSince1970 + 61) * 1000).utf8))
        #expect(later.isValid(at: now, margin: 60))
    }

    @Test func desktopAppOnlyItemNeedsSetup() {
        // Current state on this Mac: only Claude desktop app MCP entries, no claudeAiOauth.
        let json = #"{"mcpOAuth":{"some-server|abc":{"accessToken":"x","expiresAt":0}}}"#
        #expect(throws: UsageError.needsSetup(ClaudeMessages.loginWithCLI)) {
            try ClaudeParsing.tokenSet(fromCredentials: Data(json.utf8))
        }
    }

    @Test func emptyTokenNeedsSetup() {
        #expect(throws: UsageError.needsSetup(ClaudeMessages.loginWithCLI)) {
            try ClaudeParsing.tokenSet(fromCredentials: Data(creds(token: "").utf8))
        }
    }

    @Test func garbageFailsWithoutEchoingInput() {
        do {
            _ = try ClaudeParsing.tokenSet(fromCredentials: Data("not json SECRET".utf8))
            Issue.record("expected throw")
        } catch let e as UsageError {
            #expect(e == .failed(ClaudeMessages.keychainUnreadable))
            #expect(!"\(e)".contains("SECRET"))
        } catch { Issue.record("wrong error \(error)") }
    }

    @Test func securityExitCodes() {
        #expect(SecurityCLICredentialReader.error(forExitStatus: 44) == .notFound)
        #expect(SecurityCLICredentialReader.error(forExitStatus: 128) == .accessDenied)
        #expect(SecurityCLICredentialReader.error(forExitStatus: 51) == .accessDenied)
        #expect(SecurityCLICredentialReader.error(forExitStatus: 36) == .accessDenied)
        #expect(SecurityCLICredentialReader.error(forExitStatus: 1) == .failed(1))
    }

    @Test func keychainErrorMapping() {
        #expect(ClaudeSource.usageError(for: .notFound) == .needsSetup(ClaudeMessages.loginWithCLI))
        #expect(ClaudeSource.usageError(for: .accessDenied) == .needsSetup("키체인 접근을 허용해야 사용량을 읽을 수 있습니다."))
        if case .failed = ClaudeSource.usageError(for: .timedOut) {} else { Issue.record("timeout should be failed") }
    }
}

// MARK: - Usage mapping (ports of widget.pyw _plan_selftest + extras)

@Suite("Claude usage mapping")
struct ClaudeUsageMappingTests {
    @Test func ultraHasNoFiveHourAndScopedFromLimits() throws {
        let r = try usage("""
        {"five_hour": null, "seven_day": {"utilization": 6.0, "resets_at": null},
         "limits": [{"kind": "weekly_all", "percent": 6},
                    {"kind": "weekly_scoped", "percent": 4, "scope": {"model": {"display_name": "Fable"}}}]}
        """)
        #expect(r.windows.map(\.id) == ["weekly", "weekly-Fable"])
        #expect(r.windows.map(\.usedPercent) == [6, 4])
        let scoped = r.windows[1]
        #expect(scoped.name == "주간 · Fable")
        #expect(scoped.shortLabel == "F")
        #expect(scoped.durationMinutes == 10080)
        #expect(r.windows[0].resetsAt == nil)
    }

    @Test func maxProShapeHasSessionAndWeekly() throws {
        let r = try usage(#"{"five_hour": {"utilization": 30}, "seven_day": {"utilization": 10}}"#)
        #expect(r.windows.map(\.id) == ["5h", "weekly"])
        let five = r.windows[0]
        #expect(five.name == "5시간" && five.shortLabel == "5h" && five.durationMinutes == 300)
        #expect(five.usedPercent == 30 && five.remainingPercent == 70)
        let week = r.windows[1]
        #expect(week.name == "주간 전체" && week.shortLabel == "주" && week.durationMinutes == 10080)
    }

    @Test func weeklyFromLimitsWhenSevenDayAbsent() throws {
        let r = try usage(#"{"limits": [{"kind": "weekly_all", "percent": 12}]}"#)
        #expect(r.windows.map(\.id) == ["weekly"])
        #expect(r.windows[0].usedPercent == 12)
    }

    @Test func emptyObjectHasNoWindows() throws {
        let r = try usage("{}")
        #expect(r.windows.isEmpty && r.extras.isEmpty)
    }

    @Test func nonObjectBodyFails() {
        #expect(throws: UsageError.failed(ClaudeMessages.badResponse)) { try usage("null") }
        #expect(throws: UsageError.failed(ClaudeMessages.badResponse)) { try usage("<html>") }
    }

    @Test func legacySonnetOnlyWithoutScoped() throws {
        let legacy = try usage(#"{"seven_day": {"utilization": 1}, "seven_day_sonnet": {"utilization": 20, "resets_at": "2026-12-10T00:00:00Z"}}"#)
        #expect(legacy.windows.map(\.id) == ["weekly", "weekly-Sonnet"])
        #expect(legacy.windows[1].name == "주간 · Sonnet" && legacy.windows[1].shortLabel == "S")
        #expect(legacy.windows[1].resetsAt == ClaudeParsing.parseISODate("2026-12-10T00:00:00Z"))

        let both = try usage("""
        {"seven_day_sonnet": {"utilization": 20},
         "limits": [{"kind": "weekly_scoped", "percent": 3, "scope": {"model": {"display_name": "Opus"}}}]}
        """)
        #expect(both.windows.map(\.id) == ["weekly-Opus"])
    }

    @Test func scopedWithoutModelNameDefaultsToSonnet() throws {
        let r = try usage(#"{"limits": [{"kind": "weekly_scoped", "percent": 9}]}"#)
        #expect(r.windows.map(\.id) == ["weekly-Sonnet"])
    }

    @Test func percentagesAreClampedAndJunkIsZero() throws {
        let r = try usage(#"{"five_hour": {"utilization": 140}, "seven_day": {"utilization": "abc"}}"#)
        #expect(r.windows.map(\.usedPercent) == [100, 0])
        let one = try usage(#"{"five_hour": {"utilization": 1}}"#)
        #expect(one.windows[0].usedPercent == 1)
    }

    @Test func extraUsageEnabled() throws {
        #expect(try usage(#"{"extra_usage": {"is_enabled": true}}"#).extras == ["유료 추가 사용 켜짐"])
        #expect(try usage(#"{"extra_usage": {"is_enabled": false}}"#).extras.isEmpty)
        #expect(try usage(#"{"extra_usage": null}"#).extras.isEmpty)
    }

    @Test func isoDates() {
        let base = ClaudeParsing.parseISODate("2026-12-05T10:00:00Z")!
        #expect(base == Date(timeIntervalSince1970: 1_796_464_800))
        #expect(ClaudeParsing.parseISODate("2026-12-05T10:00:00.123456+00:00")!.timeIntervalSince(base) - 0.123456 < 1e-5)
        #expect(ClaudeParsing.parseISODate("2026-12-05T10:00:00.5Z") == base.addingTimeInterval(0.5))
        #expect(ClaudeParsing.parseISODate("2026-12-05T19:00:00+09:00") == base)
        #expect(ClaudeParsing.parseISODate("2026-12-05T05:00:00.000-05:00") == base)
        #expect(ClaudeParsing.parseISODate("2026-12-05T10:00:00") == base)
        #expect(ClaudeParsing.parseISODate(nil) == nil)
        #expect(ClaudeParsing.parseISODate("") == nil)
        #expect(ClaudeParsing.parseISODate("soon") == nil)
    }
}

// MARK: - Plan label (port of widget.pyw plan_label_from self-tests, server side only)

@Suite("Claude plan label")
struct ClaudePlanLabelTests {
    @Test func labels() {
        #expect(ClaudeParsing.planLabel(displayName: "Ultra", rateLimitTier: "default_claude_max_20x") == "Ultra")
        #expect(ClaudeParsing.planLabel(displayName: "Max", rateLimitTier: "default_claude_max_5x") == "Max(5x)")
        #expect(ClaudeParsing.planLabel(displayName: "Max", rateLimitTier: "default_claude_max_20x") == "Max(20x)")
        #expect(ClaudeParsing.planLabel(displayName: "Pro", rateLimitTier: "default_claude_pro") == "Pro")
        #expect(ClaudeParsing.planLabel(displayName: nil, rateLimitTier: "default_claude_max_5x") == "Max(5x)")
        #expect(ClaudeParsing.planLabel(displayName: nil, rateLimitTier: nil) == nil)
    }

    @Test func fromProfileJSON() {
        let json = #"{"account":{"email":"x"},"organization":{"plan_display_name":"Max","rate_limit_tier":"default_claude_max_20x"}}"#
        #expect(ClaudeParsing.planLabel(fromProfile: Data(json.utf8)) == "Max(20x)")
        #expect(ClaudeParsing.planLabel(fromProfile: Data(#"{"organization":null}"#.utf8)) == nil)
        #expect(ClaudeParsing.planLabel(fromProfile: Data("oops".utf8)) == nil)
    }
}

// MARK: - ClaudeSource end to end with fakes

@Suite("ClaudeSource with fakes")
struct ClaudeSourceTests {
    private static let usageBody = #"{"five_hour": {"utilization": 30, "resets_at": "2026-12-05T12:00:00.5+00:00"}, "seven_day": {"utilization": 10}, "extra_usage": {"is_enabled": true}}"#
    private static let profileBody = #"{"organization":{"plan_display_name":"Max","rate_limit_tier":"default_claude_max_5x"}}"#

    private func source(_ http: FakeHTTP, creds c: String = creds(), clock: Clock = Clock()) -> ClaudeSource {
        ClaudeSource(credentials: FakeCredentials(result: .success(c)), http: http, locks: FakeLocks(),
                     now: { clock.date }, sleep: { _ in })
    }

    @Test func fullFetchSendsHeadersAndBuildsSnapshot() async throws {
        let http = FakeHTTP(usage: .init(status: 200, body: Self.usageBody), profile: .init(status: 200, body: Self.profileBody))
        let snap = try await source(http).fetch()
        #expect(snap.plan == "Max(5x)")
        #expect(snap.windows.map(\.id) == ["5h", "weekly"])
        #expect(snap.extras == ["유료 추가 사용 켜짐"])
        let (url, headers) = http.requests[0]
        #expect(url.absoluteString == "https://api.anthropic.com/api/oauth/usage")
        #expect(headers["Authorization"] == "Bearer \(fakeToken)")
        #expect(headers["anthropic-beta"] == "oauth-2025-04-20")
        #expect(headers["User-Agent"] == "usage-widgets-mac")
        #expect(http.requests[1].0.absoluteString == "https://api.anthropic.com/api/oauth/profile")
    }

    @Test func httpStatusMapping() async {
        // 401/403 without a refresh token in the item: nothing to refresh with.
        for (status, expected) in [(401, UsageError.needsLogin(ClaudeMessages.loginExpired)),
                                   (403, .needsLogin(ClaudeMessages.loginExpired)),
                                   (500, .failed(ClaudeMessages.httpStatus(500)))] {
            let http = FakeHTTP(usage: .init(status: status, body: "{}"))
            await #expect(throws: expected) { try await source(http, creds: creds(refresh: nil)).fetch() }
        }
        #expect(throws: UsageError.needsLogin(ClaudeMessages.relogin)) {
            try ClaudeSource.check(HTTPURLResponse(url: ClaudeSource.usageURL, statusCode: 401, httpVersion: nil, headerFields: nil)!)
        }
        let limited = FakeHTTP(usage: .init(status: 429, body: "", headers: ["Retry-After": "120"]))
        await #expect(throws: UsageError.rateLimited(retryAfter: 120)) { try await source(limited).fetch() }
        let zero = FakeHTTP(usage: .init(status: 429, body: "", headers: ["Retry-After": "0"]))
        await #expect(throws: UsageError.rateLimited(retryAfter: nil)) { try await source(zero).fetch() }
        let none = FakeHTTP(usage: .init(status: 429, body: ""))
        await #expect(throws: UsageError.rateLimited(retryAfter: nil)) { try await source(none).fetch() }
    }

    @Test func expiredTokenWithoutRefreshTokenNeverHitsNetwork() async {
        let http = FakeHTTP(usage: .init(status: 200, body: Self.usageBody))
        let past = (Clock().date.timeIntervalSince1970 - 1) * 1000
        await #expect(throws: UsageError.needsLogin(ClaudeMessages.loginExpired)) {
            try await source(http, creds: creds(expiresAt: past, refresh: nil)).fetch()
        }
        #expect(http.requests.isEmpty)
    }

    @Test func keychainFailuresMap() async {
        let http = FakeHTTP(usage: .init(status: 200, body: "{}"))
        let missing = ClaudeSource(credentials: FakeCredentials(result: .failure(.notFound)), http: http,
                                   locks: FakeLocks(), now: { Date() }, sleep: { _ in })
        await #expect(throws: UsageError.needsSetup(ClaudeMessages.loginWithCLI)) { try await missing.fetch() }
        let denied = ClaudeSource(credentials: FakeCredentials(result: .failure(.accessDenied)), http: http,
                                  locks: FakeLocks(), now: { Date() }, sleep: { _ in })
        await #expect(throws: UsageError.needsSetup(ClaudeMessages.keychainDenied)) { try await denied.fetch() }
        #expect(http.requests.isEmpty)
    }

    @Test func profileFailureKeepsUsageAndOldPlan() async throws {
        let clock = Clock()
        let http = FakeHTTP(usage: .init(status: 200, body: Self.usageBody), profile: nil)
        let src = source(http, clock: clock)
        let first = try await src.fetch()
        #expect(first.plan == nil)
        #expect(first.windows.count == 2)

        http.profile = .init(status: 200, body: Self.profileBody)
        clock.date += 31 * 60
        #expect(try await src.fetch().plan == "Max(5x)")

        http.profile = .init(status: 500, body: "")
        clock.date += 7 * 3600
        #expect(try await src.fetch().plan == "Max(5x)")
    }

    @Test func planCachedForSixHoursUnlessWindowSetChanges() async throws {
        let clock = Clock()
        let http = FakeHTTP(usage: .init(status: 200, body: Self.usageBody), profile: .init(status: 200, body: Self.profileBody))
        let src = source(http, clock: clock)
        _ = try await src.fetch()
        #expect(http.profileCalls == 1)

        clock.date += 3 * 3600
        _ = try await src.fetch()
        #expect(http.profileCalls == 1)

        // Window set changes (Max -> Ultra shape): re-read immediately.
        http.usage = .init(status: 200, body: #"{"five_hour": null, "seven_day": {"utilization": 1}, "limits": [{"kind": "weekly_scoped", "percent": 2, "scope": {"model": {"display_name": "Fable"}}}]}"#)
        http.profile = .init(status: 200, body: #"{"organization":{"plan_display_name":"Ultra","rate_limit_tier":"default_claude_max_20x"}}"#)
        let ultra = try await src.fetch()
        #expect(http.profileCalls == 2)
        #expect(ultra.plan == "Ultra")
        #expect(ultra.windows.map(\.id) == ["weekly", "weekly-Fable"])

        clock.date += 6 * 3600 + 1
        _ = try await src.fetch()
        #expect(http.profileCalls == 3)
    }

    @Test func networkErrorIsFailed() async {
        final class Down: ClaudeHTTPClient, @unchecked Sendable {
            func get(_ url: URL, headers: [String: String]) async throws -> (Data, HTTPURLResponse) {
                throw URLError(.timedOut)
            }
            func post(_ url: URL, headers: [String: String], body: Data, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse) {
                throw URLError(.timedOut)
            }
        }
        let src = ClaudeSource(credentials: FakeCredentials(result: .success(creds())), http: Down(),
                               locks: FakeLocks(), now: { Clock().date }, sleep: { _ in })
        await #expect(throws: UsageError.failed(ClaudeMessages.network)) { try await src.fetch() }
    }
}

@Suite struct ClaudeSetupRetryTests {
    @Test func waitsForLoginButNotAfterDenial() {
        let source = ClaudeSource()
        #expect(source.setupRetryDelay(for: ClaudeMessages.loginWithCLI) == RefreshPolicy.interval)
        #expect(source.setupRetryDelay(for: ClaudeMessages.keychainDenied) == nil)
    }
}

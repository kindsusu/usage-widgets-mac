import Testing
import Foundation
@testable import UsageCore

/// Real `agy usage --json` line from agy 1.5.27 (2026-12-11), descriptions trimmed.
private let real = #"""
{"conversation_id":"","status":"SUCCESS","response":"Gemini Models\tWeekly Limit Remaining\t46%\t2026-12-13T04:38:32Z\n","duration_seconds":0,"num_turns":0,"command":{"name":"usage","data":{"description":"…","groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":0.4630007743835449,"reset_time":"2026-12-13T04:38:32Z"},{"id":"gemini-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":1,"reset_time":"2026-12-11T13:45:10Z"}]},{"name":"Claude and GPT models","buckets":[{"id":"3p-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":1},{"id":"3p-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":0.8}]}]}}}
"""#

@Test func agyRealOutput() throws {
    let s = try AgyParser.parse(stdout: real, stderr: "", exitCode: 0)
    #expect(s.plan == "Antigravity")
    #expect(s.windows.map(\.id) == ["weekly", "5h", "g1-weekly", "g1-5h"])
    #expect(s.windows.map(\.name) == ["주간 · Gemini", "5시간 · Gemini", "주간 · Claude and GPT", "5시간 · Claude and GPT"])
    #expect(s.windows.map(\.shortLabel) == ["주", "5h", "C", "C"])
    // Floored like the Windows widget: 46.3 % left → 46, 80 % → 80.
    #expect(s.windows.map(\.remainingPercent) == [46, 100, 100, 80])
    #expect(s.windows[0].resetsAt == ISO8601DateFormatter().date(from: "2026-12-13T04:38:32Z"))
    #expect(s.windows[2].resetsAt == nil)
    #expect(s.windows[0].durationMinutes == 10080 && s.windows[1].durationMinutes == 300)
}

@Test func agyFloorsFractions() throws {
    let data: [String: Any] = ["groups": [["name": "Gemini Models", "buckets": [
        ["window": "weekly", "remaining_fraction": 0.975], ["window": "5h", "remaining_fraction": 0.0299]]]]]
    let s = try AgyParser.parse(data: data)
    #expect(s.windows.map(\.remainingPercent) == [97, 2])
}

@Test func agyMenuBarPinsDefaultGroupPair() throws {
    let s = try AgyParser.parse(stdout: real, stderr: "", exitCode: 0)
    let bar = WindowSelection.menuBar(.agy, s.windows, narrow: false)
    #expect(bar.rows.map(\.id) == ["5h", "weekly"] && bar.hidden == 0)
    #expect(WindowSelection.menuBar(.agy, s.windows, narrow: true).rows.map(\.id) == ["weekly"])
    // Popover: the pair first, then the other group by urgency.
    #expect(WindowSelection.popover(.agy, s.windows).map(\.id) == ["5h", "weekly", "g1-5h", "g1-weekly"])
}

@Test func agyOnlyOtherWindows() throws {
    let data: [String: Any] = ["groups": [["name": "Gemini Models", "buckets": [
        ["window": "daily", "remaining_fraction": 0.5]]]]]
    let s = try AgyParser.parse(data: data)
    #expect(s.windows.map(\.id) == ["g0-daily"] && s.windows[0].name == "일간 · Gemini")
    #expect(WindowSelection.menuBar(.agy, s.windows, narrow: false).rows.map(\.id) == ["g0-daily"])
}

@Test func agySkipsBadBucketsAndFailsWhenEmpty() {
    #expect(throws: UsageError.failed("agy 응답에 사용량 한도가 없습니다.")) {
        try AgyParser.parse(data: ["groups": [["buckets": [["remaining_fraction": "x"], "junk"]]]])
    }
    #expect(throws: UsageError.failed("agy 응답에 사용량 한도가 없습니다.")) { try AgyParser.parse(data: [:]) }
}

@Test func agyIgnoresLeadingNoise() throws {
    let s = try AgyParser.parse(stdout: "Checking…\n{not json\n" + real + "\n", stderr: "", exitCode: 0)
    #expect(s.windows.count == 4)
}

@Test func agyErrors() {
    #expect(throws: UsageError.needsLogin("터미널에서 agy를 실행해 로그인하세요.")) {
        try AgyParser.parse(stdout: #"{"status":"ERROR","error":"Please sign in to continue"}"#, stderr: "", exitCode: 1)
    }
    #expect(throws: UsageError.needsLogin("터미널에서 agy를 실행해 로그인하세요.")) {
        try AgyParser.parse(stdout: "", stderr: "Error: not authenticated", exitCode: 1)
    }
    #expect(throws: UsageError.rateLimited(retryAfter: nil)) {
        try AgyParser.parse(stdout: "", stderr: "RESOURCE_EXHAUSTED (429)", exitCode: 1)
    }
    #expect(throws: UsageError.failed("agy 조회 실패 (코드 2)")) {
        try AgyParser.parse(stdout: "", stderr: "boom", exitCode: 2)
    }
}

@Test func agySourceNotFoundAndInjectedRun() async throws {
    let missing = AgySource(locate: { nil }, run: { _ in ("", "", 0) })
    await #expect(throws: UsageError.needsSetup(AgySource.notFound)) { try await missing.fetch() }
    #expect(missing.setupRetryDelay(for: AgySource.notFound) == RefreshPolicy.interval)
    let ok = AgySource(locate: { URL(fileURLWithPath: "/bin/agy") }, run: { _ in (real, "", 0) })
    #expect(try await ok.fetch().windows.count == 4)
}

@Test func agyCandidatePathsIncludeUserBin() {
    let paths = AgySource.candidatePaths(pathEnv: "/usr/bin:/bin", home: "/Users/x")
    #expect(paths.prefix(2) == ["/usr/bin/agy", "/bin/agy"])
    #expect(paths.contains("/Users/x/.local/bin/agy"))
}

@Test func agyFixturesAndCompanion() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let f = FixtureSource(kind: .agy, spec: "", now: now)
    #expect(f.snapshot.windows.count == 4 && f.snapshot.plan == "Antigravity")
    #expect(FixtureSource(kind: .agy, spec: "changed", now: now).seed != nil)
    #expect(Companion.bundleIDs(for: .agy).contains("com.google.antigravity"))
    #expect(AppKind.agy.executableName == "AgyUsageBar" && AppKind.agy.displayName == "agy")
    #expect(SelfTest.run(kind: .agy) == 0)
}

@Test func agyPopoverTexts() {
    let login = PopoverContent.make(UsageState(kind: .agy, status: .needsLogin("")), now: Date())
    #expect(login.callout?.message == "터미널에서 agy를 실행해 로그인하세요." && login.buttonTitle == "터미널 열기")
    let setup = PopoverContent.make(UsageState(kind: .agy, status: .needsSetup("")), now: Date())
    #expect(setup.buttonTitle == "agy 찾기" && setup.title == "agy 사용량")
}

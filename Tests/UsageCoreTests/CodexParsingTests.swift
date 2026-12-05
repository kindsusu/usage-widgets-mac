import Testing
import Foundation
@testable import UsageCore

private func obj(_ s: String) -> [String: Any] {
    try! JSONSerialization.jsonObject(with: Data(s.utf8)) as! [String: Any]
}

private let creditsOK = #""credits":{"hasCredits":true,"unlimited":false,"balance":"120"}"#

@Test func prolimeWeeklyOnly() throws {
    let r = obj(#"""
    {"rateLimits":{"limitId":"codex","primary":{"usedPercent":44,"windowDurationMins":10080,"resetsAt":1796888315},"secondary":null,
      "credits":{"hasCredits":false,"unlimited":false,"balance":"0"},"planType":"prolite"},
     "rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":44,"windowDurationMins":10080,"resetsAt":1796888315},"secondary":null}},
     "rateLimitResetCredits":{"availableCount":2}}
    """#)
    let s = try CodexParser.parse(result: r)
    #expect(s.plan == "prolite")
    #expect(s.windows.map(\.id) == ["weekly"])
    #expect(s.windows[0].name == "주간 전체" && s.windows[0].shortLabel == "주")
    #expect(s.windows[0].remainingPercent == 56)
    #expect(s.windows[0].resetsAt == Date(timeIntervalSince1970: 1796888315))
    #expect(s.extras == ["초기화권 2회"])
}

@Test func plusFiveHourAndWeekly() throws {
    let r = obj("""
    {"rateLimits":{"limitId":"codex","primary":{"usedPercent":10,"windowDurationMins":300,"resetsAt":1},
      "secondary":{"usedPercent":25.5,"windowDurationMins":10080,"resetsAt":2},\(creditsOK),"planType":"plus"},
     "rateLimitResetCredits":{"availableCount":1}}
    """)
    let s = try CodexParser.parse(result: r)
    #expect(s.plan == "plus")
    #expect(s.windows.map(\.id) == ["5h", "weekly"])
    #expect(s.windows[0].name == "5시간" && s.windows[0].shortLabel == "5h")
    #expect(s.extras == ["크레딧 120 · 초기화권 1회"])
}

@Test func multiBucketSkipsDefaultDuplicate() throws {
    let r = obj("""
    {"rateLimits":{"limitId":"codex","primary":{"usedPercent":10,"windowDurationMins":300,"resetsAt":1},"secondary":null,"planType":"pro"},
     "rateLimitsByLimitId":{
       "codex":{"limitId":"codex","primary":{"usedPercent":10,"windowDurationMins":300,"resetsAt":1}},
       "codex_other":{"limitId":"codex_other","limitName":null,"primary":{"usedPercent":30,"windowDurationMins":10080,"resetsAt":5},
                      "secondary":{"usedPercent":5,"windowDurationMins":1440,"resetsAt":6}}}}
    """)
    let s = try CodexParser.parse(result: r)
    #expect(s.windows.map(\.id) == ["5h", "limit-codex_other-primary", "limit-codex_other-secondary"])
    #expect(s.windows[1].name == "주간 · Codex Other" && s.windows[1].shortLabel == "추")
    #expect(s.windows[2].name == "24시간 · Codex Other")
}

@Test func otherDurationsAndNullSecondary() throws {
    let r = obj(#"""
    {"rateLimits":{"limitId":"codex","primary":{"usedPercent":1,"windowDurationMins":43200},
      "secondary":{"usedPercent":2,"windowDurationMins":1440},"planType":"team"}}
    """#)
    let s = try CodexParser.parse(result: r)
    #expect(s.windows.map(\.id) == ["limit-default-primary", "limit-default-secondary"])
    #expect(s.windows.map(\.name) == ["30일", "24시간"])
    #expect(s.windows.allSatisfy { $0.shortLabel == "기" })
    #expect(s.windows[0].resetsAt == nil)
}

@Test func unknownPlanPassThroughAndMissingPlan() throws {
    let a = try CodexParser.parse(result: obj(#"{"rateLimits":{"planType":"zz_future","primary":null,"secondary":null}}"#))
    #expect(a.plan == "zz_future" && a.windows.isEmpty)
    let b = try CodexParser.parse(result: obj(#"{"rateLimits":{"primary":null}}"#))
    #expect(b.plan == nil)
}

@Test func unlimitedCredits() throws {
    let s = try CodexParser.parse(result: obj(#"""
    {"rateLimits":{"credits":{"hasCredits":true,"unlimited":true,"balance":"5"}},"rateLimitResetCredits":{"availableCount":0}}
    """#))
    #expect(s.extras == ["크레딧 무제한"])
}

@Test func errorClassification() {
    #expect(CodexParser.classify("Not logged in") == .needsLogin("Codex에 로그인하세요."))
    #expect(CodexParser.classify("Unauthorized") == .needsLogin("Codex에 로그인하세요."))
    #expect(CodexParser.classify("429 too many requests") == .rateLimited(retryAfter: nil))
    if case .failed = CodexParser.classify("boom") {} else { Issue.record("expected failed") }
}

@Test func fetchFlow() async throws {
    let missing = CodexSource(locate: { nil }, run: { _ in [:] })
    do { _ = try await missing.fetch(); Issue.record("expected throw") }
    catch let e as UsageError { #expect(e == .needsSetup("Codex를 찾을 수 없습니다. ChatGPT 앱 또는 Codex CLI를 설치하세요.")) }

    let rpcErr = CodexSource(locate: { URL(fileURLWithPath: "/x") }, run: { _ in throw CodexRPCError(message: "auth required") })
    do { _ = try await rpcErr.fetch(); Issue.record("expected throw") }
    catch let e as UsageError { #expect(e == .needsLogin("Codex에 로그인하세요.")) }

    let ok = CodexSource(locate: { URL(fileURLWithPath: "/x") }, run: { _ in
        ["rateLimits": ["planType": "plus", "primary": ["usedPercent": 50, "windowDurationMins": 300]]]
    })
    let s = try await ok.fetch()
    #expect(s.windows.first?.remainingPercent == 50)
}

@Test func candidatePathOrder() {
    let c = CodexSource.candidatePaths(pathEnv: "/a:/b", home: "/h")
    #expect(Array(c.prefix(3)) == ["/a/codex", "/b/codex", "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex"])
    #expect(c.last == "/h/.local/bin/codex")
}

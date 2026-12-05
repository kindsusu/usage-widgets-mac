import Foundation

/// User-facing messages of the Claude source. Never interpolate credentials into these.
enum ClaudeMessages {
    static let loginWithCLI = "Claude Code CLI에 로그인하면 3분 안에 자동으로 읽습니다. 터미널에서 claude auth login"
    static let keychainDenied = "키체인 접근을 허용해야 사용량을 읽을 수 있습니다."
    static let relogin = "Claude Code를 열어 로그인을 갱신하세요."
    static let keychainUnreadable = "키체인 항목을 읽지 못했습니다."
    static let keychainTimeout = "키체인 응답이 없습니다. 잠시 후 다시 시도합니다."
    static let network = "네트워크 오류로 사용량을 읽지 못했습니다."
    static let badResponse = "사용량 응답을 해석하지 못했습니다."
    static func httpStatus(_ code: Int) -> String { "사용량 서버 오류 (HTTP \(code))" }
    static let extraUsageOn = "유료 추가 사용 켜짐"

    // Token refresh. Never interpolate tokens or item content.
    static let loginExpired = "Claude 로그인이 만료됐습니다. 터미널에서 claude auth login"
    static let refreshNetwork = "네트워크 오류로 로그인 토큰을 갱신하지 못했습니다. 다음 확인 때 다시 시도합니다."
    static let refreshBusy = "Claude Code가 로그인 토큰을 갱신하고 있습니다. 다음 확인 때 다시 읽습니다."
    static let refreshBadResponse = "토큰 갱신 응답을 해석하지 못했습니다."
    static func refreshHTTP(_ code: Int) -> String { "토큰 갱신 서버 오류 (HTTP \(code))" }
    static func refreshBackoff(_ seconds: TimeInterval) -> String {
        "토큰 갱신을 잠시 미룹니다 (서버 제한). \(max(1, Int((seconds / 60).rounded(.up))))분 후 다시 시도합니다."
    }
}

/// Pure parsing of the Keychain item and the OAuth API responses. No I/O.
enum ClaudeParsing {

    /// Reads the OAuth token set from the Keychain item's JSON. Expiry is not judged here.
    /// Throws `UsageError` only; error messages never contain any part of the input.
    static func tokenSet(fromCredentials data: Data) throws -> OAuthTokenSet {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw UsageError.failed(ClaudeMessages.keychainUnreadable)
        }
        guard let oauth = root["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String, !token.isEmpty else {
            throw UsageError.needsSetup(ClaudeMessages.loginWithCLI)
        }
        let refresh = (oauth["refreshToken"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let expires = number(oauth["expiresAt"]).flatMap { $0 > 0 && $0.isFinite ? Int64($0) : nil }
        return OAuthTokenSet(accessToken: token, refreshToken: refresh, expiresAt: expires)
    }

    /// Maps `/api/oauth/usage` to windows (display order) and extras.
    static func usage(from data: Data) throws -> (windows: [UsageWindow], extras: [String]) {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw UsageError.failed(ClaudeMessages.badResponse)
        }
        return usage(from: root)
    }

    static func usage(from data: [String: Any]) -> (windows: [UsageWindow], extras: [String]) {
        var windows: [UsageWindow] = []
        let limits = (data["limits"] as? [Any])?.compactMap { $0 as? [String: Any] } ?? []

        if let five = data["five_hour"] as? [String: Any] {
            windows.append(UsageWindow(id: "5h", name: "5시간", shortLabel: "5h",
                                       usedPercent: percent(five["utilization"]),
                                       resetsAt: parseISODate(five["resets_at"]), durationMinutes: 300))
        }

        if let week = data["seven_day"] as? [String: Any] {
            windows.append(weekly(percent(week["utilization"]), parseISODate(week["resets_at"])))
        } else if let all = limits.first(where: { $0["kind"] as? String == "weekly_all" }) {
            windows.append(weekly(percent(all["percent"]), parseISODate(all["resets_at"])))
        }

        let scoped = limits.filter { $0["kind"] as? String == "weekly_scoped" }
        if !scoped.isEmpty {
            for lim in scoped {
                let model = ((lim["scope"] as? [String: Any])?["model"] as? [String: Any])?["display_name"] as? String
                let w = scopedWeekly(model, percent(lim["percent"]), parseISODate(lim["resets_at"]))
                if !windows.contains(where: { $0.id == w.id }) { windows.append(w) }
            }
        } else if let sonnet = data["seven_day_sonnet"] as? [String: Any] {
            windows.append(scopedWeekly("Sonnet", percent(sonnet["utilization"]), parseISODate(sonnet["resets_at"])))
        }

        var extras: [String] = []
        if (data["extra_usage"] as? [String: Any])?["is_enabled"] as? Bool == true {
            extras.append(ClaudeMessages.extraUsageOn)
        }
        return (windows, extras)
    }

    /// Plan label from `/api/oauth/profile`. nil when the response has no usable plan.
    static func planLabel(fromProfile data: Data) -> String? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let org = root["organization"] as? [String: Any] else { return nil }
        return planLabel(displayName: org["plan_display_name"] as? String,
                         rateLimitTier: org["rate_limit_tier"] as? String)
    }

    /// The server's display name is used as-is; only "Max" gets the tier multiplier.
    /// Ultra reports a max_20x tier but stays "Ultra".
    static func planLabel(displayName: String?, rateLimitTier: String?) -> String? {
        let tier = (rateLimitTier ?? "").lowercased()
        let mult = tier.contains("max_20x") ? "(20x)" : tier.contains("max_5x") ? "(5x)" : ""
        let name = (displayName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty {
            return name.lowercased() == "max" ? name + mult : name
        }
        return mult.isEmpty ? nil : "Max" + mult
    }

    /// ISO-8601 with or without fractional seconds (any number of digits) and with Z or an offset.
    static func parseISODate(_ value: Any?) -> Date? {
        guard var s = (value as? String)?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        var fraction = 0.0
        if let dot = s.firstIndex(of: "."), let tIdx = s.firstIndex(of: "T"), dot > tIdx {
            var end = s.index(after: dot)
            while end < s.endIndex, s[end].isASCII, s[end].isNumber { end = s.index(after: end) }
            let digits = s[s.index(after: dot)..<end]
            if !digits.isEmpty { fraction = Double("0." + digits) ?? 0 }
            s.removeSubrange(dot..<end)
        }
        // A timestamp without a zone is taken as UTC.
        if let tIdx = s.firstIndex(of: "T") {
            let time = s[tIdx...]
            if !time.hasSuffix("Z") && !time.contains("+") && !time.contains("-") { s += "Z" }
        }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s).map { $0.addingTimeInterval(fraction) }
    }

    // MARK: - Helpers

    private static func weekly(_ used: Double, _ resets: Date?) -> UsageWindow {
        UsageWindow(id: "weekly", name: "주간 전체", shortLabel: "주", usedPercent: used,
                    resetsAt: resets, durationMinutes: 10080)
    }

    private static func scopedWeekly(_ model: String?, _ used: Double, _ resets: Date?) -> UsageWindow {
        let trimmed = (model ?? "").trimmingCharacters(in: .whitespaces)
        let m = trimmed.isEmpty ? "Sonnet" : trimmed
        return UsageWindow(id: "weekly-\(m)", name: "주간 · \(m)", shortLabel: String(m.prefix(1)),
                           usedPercent: used, resetsAt: resets, durationMinutes: 10080)
    }

    /// Used percentage clamped to 0...100; missing or junk is 0.
    static func percent(_ v: Any?) -> Double {
        guard let d = number(v), d.isFinite else { return 0 }
        return max(0, min(100, d))
    }

    static func number(_ v: Any?) -> Double? {
        if let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.doubleValue }
        if let s = v as? String { return Double(s) }
        return nil
    }
}

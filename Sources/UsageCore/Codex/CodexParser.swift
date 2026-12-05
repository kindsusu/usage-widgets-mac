import Foundation

/// JSON-RPC level error returned by `codex app-server`.
struct CodexRPCError: Error { let message: String }

/// Pure mapping from the `account/rateLimits/read` result to a snapshot.
enum CodexParser {
    static func parse(result: [String: Any], now: Date = Date()) throws -> UsageSnapshot {
        guard let limits = result["rateLimits"] as? [String: Any] else {
            throw UsageError.failed("Codex 응답 형식을 해석할 수 없습니다.")
        }
        var windows: [UsageWindow] = []
        var used = Set<String>()
        func add(_ w: UsageWindow?) {
            guard let w, !used.contains(w.id) else { return }
            used.insert(w.id); windows.append(w)
        }

        for slot in ["primary", "secondary"] {
            guard let d = limits[slot] as? [String: Any], let pct = number(d["usedPercent"]) else { continue }
            let mins = number(d["windowDurationMins"]).map { Int($0) }
            let reset = number(d["resetsAt"]).map { Date(timeIntervalSince1970: $0) }
            var id: String, name: String, short: String
            switch mins {
            case 300: (id, name, short) = ("5h", "5시간", "5h")
            case 10080: (id, name, short) = ("weekly", "주간 전체", "주")
            default: (id, name, short) = ("limit-default-\(slot)", durationName(mins), "기")
            }
            if used.contains(id) { id = "limit-default-\(slot)" }
            add(UsageWindow(id: id, name: name, shortLabel: short, usedPercent: pct, resetsAt: reset, durationMinutes: mins))
        }

        let defaultKey = limits["limitId"] as? String
        if let byId = result["rateLimitsByLimitId"] as? [String: Any] {
            for key in byId.keys.sorted() where key != defaultKey {
                guard let b = byId[key] as? [String: Any] else { continue }
                let label = (b["limitName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? readable(key)
                for slot in ["primary", "secondary"] {
                    guard let d = b[slot] as? [String: Any], let pct = number(d["usedPercent"]) else { continue }
                    let mins = number(d["windowDurationMins"]).map { Int($0) }
                    let reset = number(d["resetsAt"]).map { Date(timeIntervalSince1970: $0) }
                    let prefix = mins == 10080 ? "주간" : durationName(mins)
                    add(UsageWindow(id: "limit-\(key)-\(slot)", name: "\(prefix) · \(label)", shortLabel: "추",
                                    usedPercent: pct, resetsAt: reset, durationMinutes: mins))
                }
            }
        }

        var parts: [String] = []
        if let c = limits["credits"] as? [String: Any] {
            if (c["unlimited"] as? Bool) == true {
                parts.append("크레딧 무제한")
            } else if (c["hasCredits"] as? Bool) == true, let bal = balanceString(c["balance"]) {
                parts.append("크레딧 \(bal)")
            }
        }
        if let r = result["rateLimitResetCredits"] as? [String: Any], let n = number(r["availableCount"]), n > 0 {
            parts.append("초기화권 \(Int(n))회")
        }
        let plan = (limits["planType"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return UsageSnapshot(plan: plan, windows: windows, extras: parts.isEmpty ? [] : [parts.joined(separator: " · ")], fetchedAt: now)
    }

    /// Maps a JSON-RPC error message to a UsageError.
    static func classify(_ message: String) -> UsageError {
        let m = message.lowercased()
        if ["login", "log in", "logged in", "auth", "unauthorized", "sign in", "signed in"].contains(where: m.contains) {
            return .needsLogin("Codex에 로그인하세요.")
        }
        if ["too many requests", "429", "rate limited", "rate-limited"].contains(where: m.contains) {
            return .rateLimited(retryAfter: nil)
        }
        return .failed("Codex 조회 실패: \(String(message.prefix(120)))")
    }

    static func number(_ v: Any?) -> Double? {
        if let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.doubleValue }
        if let s = v as? String { return Double(s) }
        return nil
    }

    private static func balanceString(_ v: Any?) -> String? {
        if let s = v as? String, !s.isEmpty { return s }
        if let n = number(v) { return n == n.rounded() ? String(Int(n)) : String(n) }
        return nil
    }

    static func durationName(_ mins: Int?) -> String {
        guard let m = mins, m > 0 else { return "기타" }
        if m <= 1440, m % 60 == 0 { return "\(m / 60)시간" }
        if m % 1440 == 0 { return "\(m / 1440)일" }
        if m % 60 == 0 { return "\(m / 60)시간" }
        return "\(m)분"
    }

    static func readable(_ key: String) -> String {
        key.split(whereSeparator: { $0 == "_" || $0 == "-" })
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }
}

import Foundation

/// Pure mapping from `agy usage --json` output to a snapshot.
///
/// Shape (agy 1.5.27, checked 2026-12-11):
/// `{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[
///   {"id":"gemini-weekly","window":"weekly","remaining_fraction":0.46,"reset_time":"2026-12-13T04:38:32Z"},
///   {"id":"gemini-5h","window":"5h","remaining_fraction":1,"reset_time":"…"}]},
///  {"name":"Claude and GPT models","buckets":[…]}]}}}`
///
/// Window ids: the first group (the default model family) gets `5h` / `weekly` so the menu bar pins them;
/// every other group gets `g<index>-<window>`. Percentages are floored like the Windows widget
/// (97.5 % left shows as 97 %).
enum AgyParser {
    static let loginWords = ["login", "log in", "sign in", "signin", "signed in", "unauthenticated",
                             "not authenticated", "credential", "oauth"]
    static let rateWords = ["429", "rate limit", "rate-limited", "resource_exhausted", "too many requests"]

    /// The last line of stdout that parses as a JSON object (agy may print progress lines first).
    static func payload(from stdout: String) -> [String: Any]? {
        for line in stdout.split(whereSeparator: \.isNewline).reversed() {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("{"), let o = try? JSONSerialization.jsonObject(with: Data(t.utf8)) as? [String: Any] else { continue }
            return o
        }
        return nil
    }

    /// Whole process output → snapshot or a UsageError.
    static func parse(stdout: String, stderr: String, exitCode: Int32, now: Date = Date()) throws -> UsageSnapshot {
        guard let p = payload(from: stdout) else {
            throw classify(stderr + "\n" + stdout, code: "\(exitCode)")
        }
        guard (p["status"] as? String) == "SUCCESS" else {
            let raw = (try? JSONSerialization.data(withJSONObject: p)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            throw classify(raw + "\n" + stderr, code: (p["status"] as? String) ?? "\(exitCode)")
        }
        let data = (p["command"] as? [String: Any])?["data"] as? [String: Any] ?? [:]
        return try parse(data: data, now: now)
    }

    /// `command.data` → snapshot. Throws when there is no bucket at all.
    static func parse(data: [String: Any], now: Date = Date()) throws -> UsageSnapshot {
        let groups = (data["groups"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        var windows: [UsageWindow] = []
        var seen = Set<String>()
        for (gi, g) in groups.enumerated() {
            let group = groupName(g["name"] as? String)
            for case let b as [String: Any] in (g["buckets"] as? [Any] ?? []) {
                guard let rem = number(b["remaining_fraction"]) else { continue }
                let left = max(0, min(100, (rem * 100 + 1e-9).rounded(.down)))
                let win = ((b["window"] as? String) ?? "").lowercased()
                let mins = minutes(win)
                let period = periodName(win, minutes: mins, fallback: b["name"] as? String)
                var id: String, name: String, short: String
                if gi == 0, mins == 300 {
                    (id, name, short) = ("5h", "5시간", "5h")
                } else if gi == 0, mins == 10080 {
                    (id, name, short) = ("weekly", "주간", "주")
                } else {
                    id = "g\(gi)-\(win.isEmpty ? (b["id"] as? String ?? "bucket") : win)"
                    name = period
                    short = gi == 0 ? String(period.prefix(2)) : String(group.prefix(1)).uppercased()
                }
                if !group.isEmpty { name += " · " + group }
                while seen.contains(id) { id += "+" }
                seen.insert(id)
                windows.append(UsageWindow(id: id, name: name, shortLabel: short.isEmpty ? "기" : short,
                                           usedPercent: 100 - left, resetsAt: date(b["reset_time"]),
                                           durationMinutes: mins))
            }
        }
        guard !windows.isEmpty else { throw UsageError.failed("agy 응답에 사용량 한도가 없습니다.") }
        return UsageSnapshot(plan: "Antigravity", windows: windows, fetchedAt: now)
    }

    static func classify(_ text: String, code: String) -> UsageError {
        let m = text.lowercased()
        if loginWords.contains(where: m.contains) {
            return .needsLogin("터미널에서 agy를 실행해 로그인하세요.")
        }
        if rateWords.contains(where: m.contains) { return .rateLimited(retryAfter: nil) }
        return .failed("agy 조회 실패 (코드 \(code))")
    }

    /// "Gemini Models" → "Gemini", "Claude and GPT models" → "Claude and GPT".
    static func groupName(_ raw: String?) -> String {
        var s = (raw ?? "").trimmingCharacters(in: .whitespaces)
        for suffix in [" Models", " models", " Model", " model"] where s.hasSuffix(suffix) {
            s.removeLast(suffix.count)
            break
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    static func minutes(_ window: String) -> Int? {
        switch window {
        case "5h", "five_hour", "fivehour": return 300
        case "hourly", "1h": return 60
        case "daily", "1d", "24h": return 1440
        case "weekly", "7d", "seven_day": return 10080
        default: return nil
        }
    }

    static func periodName(_ window: String, minutes: Int?, fallback: String?) -> String {
        switch minutes {
        case 300: return "5시간"
        case 60: return "1시간"
        case 1440: return "일간"
        case 10080: return "주간"
        default:
            if window == "monthly" { return "월간" }
            let f = (fallback ?? "").replacingOccurrences(of: " Remaining", with: "")
            return f.isEmpty ? (window.isEmpty ? "기타" : window) : f
        }
    }

    static func number(_ v: Any?) -> Double? {
        if let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.doubleValue }
        if let s = v as? String { return Double(s) }
        return nil
    }

    static func date(_ v: Any?) -> Date? {
        guard let s = v as? String, !s.isEmpty else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}

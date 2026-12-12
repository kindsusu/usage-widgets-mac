import Foundation

/// Canned data like the mockup presets, for screenshots and manual checks.
/// Selected with the `USAGE_FIXTURE` environment variable: a comma-separated list of one preset
/// (`claude-pro`, `claude-max5x`, `claude-max20x`, `claude-ultra`, `codex-prolite`, `codex-plus`, `codex-pro`,
/// `agy-gemini`, `agy-both`)
/// and/or one state (`error`, `login`, `setup`, `ratelimited`, `stale`, `empty`, `changed`).
/// A preset for the other app falls back to this app's default preset.
public struct FixtureSource: UsageSource {
    public let kind: AppKind
    /// Returned by `fetch()` when there is no failure.
    public let snapshot: UsageSnapshot
    /// Last good snapshot the controller starts with (error / rate-limit / stale / changed states).
    public let seed: UsageSnapshot?
    public let failure: UsageError?
    /// `stale`: the fetch never finishes, so the seeded values age past the stale threshold.
    public let hangs: Bool

    public static let presetNames = ["claude-pro", "claude-max5x", "claude-max20x", "claude-ultra",
                                     "codex-prolite", "codex-plus", "codex-pro", "agy-gemini", "agy-both"]
    public static let stateNames = ["error", "login", "setup", "ratelimited", "stale", "empty", "changed"]

    public init(kind: AppKind, spec: String, now: Date = Date()) {
        let tokens = spec.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        let named = tokens.first { $0.hasPrefix(kind.rawValue + "-") && Self.presetNames.contains($0) }
        let preset = named ?? Self.defaults(kind).preset
        let state = tokens.first { Self.stateNames.contains($0) }
        // Last good read 8 minutes ago; reset times stay anchored to now.
        func old(_ name: String) -> UsageSnapshot? {
            var s = Self.preset(name, now: now)
            s?.fetchedAt = now.addingTimeInterval(-480)
            return s
        }

        self.kind = kind
        var snapshot = Self.preset(preset, now: now)!
        var seed: UsageSnapshot?
        var failure: UsageError?
        var hangs = false
        switch state {
        case "error":
            seed = old(preset)
            failure = .failed("사용량을 불러오지 못했습니다.")
        case "ratelimited":
            seed = old(preset)
            failure = .rateLimited(retryAfter: 120)
        case "stale":
            seed = old(preset)
            hangs = true
        case "login":
            failure = .needsLogin(PopoverContent.loginFallback(kind))
        case "setup":
            failure = .needsSetup(kind == .claude
                ? "Claude Code CLI에서 로그인하면 사용량을 읽을 수 있습니다. 터미널에서 claude 실행 후 /login"
                : PopoverContent.setupFallback(kind))
        case "empty":
            snapshot.windows = []
            snapshot.extras = []
        case "changed":
            let d = Self.defaults(kind)
            if named == nil { snapshot = Self.preset(d.changed, now: now)! }
            let (old, alt) = (d.old, d.alt)
            seed = Self.preset(named == old ? alt : old, now: now.addingTimeInterval(-180))
        default:
            break
        }
        self.snapshot = snapshot
        self.seed = seed
        self.failure = failure
        self.hangs = hangs
    }

    /// Per app: default preset, the one `changed` shows, and the two it may have changed from.
    static func defaults(_ kind: AppKind) -> (preset: String, changed: String, old: String, alt: String) {
        switch kind {
        case .claude: return ("claude-max5x", "claude-ultra", "claude-max5x", "claude-pro")
        case .codex: return ("codex-plus", "codex-pro", "codex-prolite", "codex-plus")
        case .agy: return ("agy-both", "agy-both", "agy-gemini", "agy-gemini")
        }
    }

    public func fetch() async throws -> UsageSnapshot {
        if hangs { try await Task.sleep(nanoseconds: 86_400 * 1_000_000_000) }
        try await Task.sleep(nanoseconds: 300_000_000)
        if let failure { throw failure }
        var s = snapshot
        s.fetchedAt = Date()
        return s
    }

    /// Mockup presets. Reset offsets: 5h 42 min, weekly 3015 min, model-scoped 4260 min.
    public static func preset(_ name: String, now: Date) -> UsageSnapshot? {
        func w(_ id: String, _ name: String, _ short: String, remaining: Double, minutes: Double, duration: Int) -> UsageWindow {
            UsageWindow(id: id, name: name, shortLabel: short, usedPercent: 100 - remaining,
                        resetsAt: now.addingTimeInterval(minutes * 60), durationMinutes: duration)
        }
        let hourly = { (r: Double) in w("5h", "5시간", "5h", remaining: r, minutes: 42, duration: 300) }
        let weekly = { (r: Double) in w("weekly", "주간 전체", "주", remaining: r, minutes: 3015, duration: 10080) }
        let scoped = { (model: String, short: String, r: Double) in
            w("weekly-" + model, "주간 · " + model, short, remaining: r, minutes: 4260, duration: 10080)
        }
        switch name {
        case "claude-pro": return UsageSnapshot(plan: "Pro", windows: [hourly(18), weekly(68)], fetchedAt: now)
        case "claude-max5x": return UsageSnapshot(plan: "Max(5x)", windows: [hourly(64), weekly(49), scoped("Sonnet", "S", 27)], fetchedAt: now)
        case "claude-max20x": return UsageSnapshot(plan: "Max(20x)", windows: [hourly(78), weekly(58), scoped("Fable", "F", 14)],
                                                   extras: ["유료 추가 사용 켜짐"], fetchedAt: now)
        case "claude-ultra": return UsageSnapshot(plan: "Ultra", windows: [weekly(38), scoped("Fable", "F", 73)], fetchedAt: now)
        case "codex-prolite": return UsageSnapshot(plan: "prolite", windows: [weekly(45)], fetchedAt: now)
        case "codex-plus": return UsageSnapshot(plan: "plus", windows: [hourly(58), weekly(34)], fetchedAt: now)
        case "codex-pro":
            let bonus = w("limit-bonus-secondary", "주간 · 추가 버킷", "추", remaining: 16, minutes: 4260, duration: 10080)
            return UsageSnapshot(plan: "pro", windows: [hourly(70), weekly(55), bonus],
                                 extras: ["크레딧 120 · 초기화권 1회"], fetchedAt: now)
        case "agy-gemini":
            let w5 = w("5h", "5시간 · Gemini", "5h", remaining: 100, minutes: 42, duration: 300)
            let ww = w("weekly", "주간 · Gemini", "주", remaining: 46, minutes: 3015, duration: 10080)
            return UsageSnapshot(plan: "Antigravity", windows: [ww, w5], fetchedAt: now)
        case "agy-both":
            let w5 = w("5h", "5시간 · Gemini", "5h", remaining: 72, minutes: 42, duration: 300)
            let ww = w("weekly", "주간 · Gemini", "주", remaining: 46, minutes: 3015, duration: 10080)
            let cw = w("g1-weekly", "주간 · Claude and GPT", "C", remaining: 88, minutes: 4260, duration: 10080)
            let c5 = w("g1-5h", "5시간 · Claude and GPT", "C", remaining: 31, minutes: 120, duration: 300)
            return UsageSnapshot(plan: "Antigravity", windows: [ww, w5, cw, c5], fetchedAt: now)
        default: return nil
        }
    }
}

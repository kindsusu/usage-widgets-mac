import Foundation

/// Which menu bar app is running. All apps share UsageCore.
/// Case order is also the left-of-notch stacking order (first = next to the notch).
public enum AppKind: String, Sendable, CaseIterable {
    case claude, codex, agy
    public var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .agy: return "agy"
        }
    }
    /// Executable name, also the release asset name (`<name>.zip`).
    public var executableName: String {
        switch self {
        case .claude: return "ClaudeUsageBar"
        case .codex: return "CodexUsageBar"
        case .agy: return "AgyUsageBar"
        }
    }
}

/// One usage limit window exactly as the server returned it.
/// Window id conventions (menu bar rules depend on them):
/// - Claude: "5h" (five_hour), "weekly" (seven_day / weekly_all), "weekly-<Model>" (weekly_scoped, e.g. "weekly-Fable").
/// - Codex: "5h" for windowDurationMins 300, "weekly" for 10080 on the default limit; other buckets use "limit-<limitId>-<slot>".
/// - agy: "5h" and "weekly" for the first model group (Gemini); other groups use "g<index>-<window>".
public struct UsageWindow: Sendable, Equatable, Identifiable {
    public var id: String
    /// Popover label, e.g. "5시간", "주간 전체", "주간 · Fable".
    public var name: String
    /// Menu bar label, at most 2 characters wide: "5h", "주", "F", "추".
    public var shortLabel: String
    /// Used share 0...100 as reported by the server.
    public var usedPercent: Double
    public var resetsAt: Date?
    public var durationMinutes: Int?

    public init(id: String, name: String, shortLabel: String, usedPercent: Double, resetsAt: Date? = nil, durationMinutes: Int? = nil) {
        self.id = id; self.name = name; self.shortLabel = shortLabel
        self.usedPercent = usedPercent; self.resetsAt = resetsAt; self.durationMinutes = durationMinutes
    }

    /// Remaining share 0...100, rounded. The UI always shows remaining, never used.
    public var remainingPercent: Int { max(0, min(100, Int((100 - usedPercent).rounded()))) }
}

/// One successful read of an account's limits.
public struct UsageSnapshot: Sendable, Equatable {
    /// Plan shown in the popover badge, e.g. "Max(5x)", "Ultra", or Codex's raw planType such as "prolite".
    public var plan: String?
    /// Only the windows the server returned. Never padded with per-plan defaults.
    public var windows: [UsageWindow]
    /// Footnotes under the meters, e.g. "유료 추가 사용 켜짐", "크레딧 120 · 초기화권 1회".
    public var extras: [String]
    public var fetchedAt: Date

    public init(plan: String?, windows: [UsageWindow], extras: [String] = [], fetchedAt: Date = Date()) {
        self.plan = plan; self.windows = windows; self.extras = extras; self.fetchedAt = fetchedAt
    }
}

/// Failures a source reports. Messages are Korean, user-facing, and must never contain tokens.
public enum UsageError: Error, Sendable, Equatable {
    /// First-run problem the user must fix, e.g. Keychain access, Codex not found.
    case needsSetup(String)
    /// Credentials missing or expired.
    case needsLogin(String)
    /// HTTP 429 or equivalent. nil means use the controller's backoff.
    case rateLimited(retryAfter: TimeInterval?)
    /// Anything else (network, parse). Shown as 조회 오류 with the last good values kept.
    case failed(String)
}

/// A data source. Implementations must be safe to call every 180 s and must not write credentials anywhere,
/// except that `ClaudeSource` writes refreshed OAuth tokens back into the Claude Code Keychain item they came from.
public protocol UsageSource: Sendable {
    var kind: AppKind { get }
    func fetch() async throws -> UsageSnapshot
    /// How long to wait before checking again by itself after `needsSetup(message)`.
    /// nil = only on a manual refresh or wake (for setups whose check could prompt the user).
    func setupRetryDelay(for message: String) -> TimeInterval?
}

extension UsageSource {
    public func setupRetryDelay(for message: String) -> TimeInterval? { nil }
}

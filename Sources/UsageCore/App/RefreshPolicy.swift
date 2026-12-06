import Foundation

/// Poll timing per DESIGN.md: 180 s polls, manual refresh at most every 30 s,
/// 429 backoff 180 → 360 → 720 s (cap 15 min) unless the server gives Retry-After.
public struct RefreshPolicy: Sendable, Equatable {
    public static let interval: TimeInterval = 180
    public static let manualMinimum: TimeInterval = 30
    public static let backoffCap: TimeInterval = 900

    public private(set) var backoffStep = 0

    public init() {}

    public mutating func delayAfterSuccess() -> TimeInterval {
        backoffStep = 0
        return Self.interval
    }

    public mutating func delayAfterRateLimit(retryAfter: TimeInterval?) -> TimeInterval {
        if let r = retryAfter, r > 0 { return r }
        let delay = min(Self.backoffCap, Self.interval * pow(2, Double(backoffStep)))
        backoffStep += 1
        return delay
    }

    /// Seconds to wait after polling resumes (the widget was hidden); 0 = now.
    /// Keeps hide/show cycles from polling faster than `interval`.
    public static func resumeWait(lastAttempt: Date?, now: Date) -> TimeInterval {
        guard let last = lastAttempt else { return 0 }
        return max(0, interval - now.timeIntervalSince(last))
    }

    /// Seconds to wait before a manual refresh may run; 0 = now.
    public static func manualWait(lastAttempt: Date?, now: Date) -> TimeInterval {
        guard let last = lastAttempt else { return 0 }
        return max(0, manualMinimum - now.timeIntervalSince(last))
    }
}

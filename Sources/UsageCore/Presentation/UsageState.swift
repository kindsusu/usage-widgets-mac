import Foundation

/// Outcome of the latest fetch attempt.
public enum SourceStatus: Sendable, Equatable {
    /// No result yet (first launch, or a fetch in flight after a long gap).
    case loading
    case ok
    case failed(String)
    case rateLimited(until: Date)
    case needsLogin(String)
    case needsSetup(String)
}

/// Everything the UI draws from. Owned by `UsageController`, rendered by pure builders below.
public struct UsageState: Sendable, Equatable {
    public var kind: AppKind
    /// Last good snapshot, kept through errors.
    public var snapshot: UsageSnapshot?
    public var status: SourceStatus
    /// One-time plan / window-set change notice.
    public var notice: String?

    /// Snapshot older than this (2 missed 180 s polls) is marked stale.
    public static let staleAfter: TimeInterval = 360

    public init(kind: AppKind, snapshot: UsageSnapshot? = nil, status: SourceStatus = .loading, notice: String? = nil) {
        self.kind = kind; self.snapshot = snapshot; self.status = status; self.notice = notice
    }

    public var windows: [UsageWindow] { snapshot?.windows ?? [] }

    /// Values are old, but nothing failed outright.
    public func isStale(now: Date) -> Bool {
        guard let s = snapshot else { return false }
        switch status {
        case .ok, .loading: return now.timeIntervalSince(s.fetchedAt) > Self.staleAfter
        default: return false
        }
    }

    /// Fresh = last fetch succeeded and is recent.
    public func isFresh(now: Date) -> Bool { status == .ok && !isStale(now: now) }

    /// Glyph under the mark when rows are still shown: stale `◷`, error `×`, rate-limited `Ⅱ`.
    public func statusGlyph(now: Date) -> String? {
        guard !windows.isEmpty else { return nil }
        switch status {
        case .rateLimited: return "Ⅱ"
        case .failed, .needsLogin, .needsSetup: return "×"
        case .ok, .loading: return isStale(now: now) ? "◷" : nil
        }
    }

    /// Short phrase for the accessibility label when not fresh.
    func statusPhrase(now: Date) -> String? {
        switch status {
        case .loading where snapshot == nil: return "확인 중"
        case .failed: return "조회 오류"
        case .rateLimited: return "요청 제한"
        case .needsLogin: return "로그인 필요"
        case .needsSetup: return "처음 설정"
        case .ok where windows.isEmpty: return "한도 없음"
        default: return isStale(now: now) ? "업데이트 지연" : nil
        }
    }
}

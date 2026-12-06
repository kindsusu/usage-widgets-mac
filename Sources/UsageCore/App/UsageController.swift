import Foundation
import Combine

/// Polls the source and owns `UsageState`. Main thread only.
@MainActor
public final class UsageController: ObservableObject {
    @Published public private(set) var state: UsageState
    /// Ticks every 30 s so relative times, countdowns and staleness redraw.
    @Published public private(set) var now = Date()

    public let source: any UsageSource
    private var policy = RefreshPolicy()
    private var tracker = ChangeTracker()
    private var pollTimer: Timer?
    private var tickTimer: Timer?
    private var inFlight = false
    private var lastAttempt: Date?
    /// The widget is hidden (companion app closed): no polling until resumed.
    public private(set) var paused = false

    public init(source: any UsageSource) {
        self.source = source
        state = UsageState(kind: source.kind)
    }

    /// Start from a known last-good snapshot (fixtures). Also sets the change baseline.
    public func seed(_ snapshot: UsageSnapshot) {
        state.snapshot = snapshot
        _ = tracker.observe(snapshot)
    }

    public func start() {
        tickTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.now = Date() }
        }
        refresh()
    }

    /// `manual` = user asked (menu, ⌘R, popover button): limited to once per 30 s.
    public func refresh(manual: Bool = false) {
        guard !inFlight, !paused else { return }
        let t = Date()
        if case .rateLimited(let until) = state.status, until > t {
            if !manual { schedule(after: until.timeIntervalSince(t)) }
            return
        }
        if manual {
            let wait = RefreshPolicy.manualWait(lastAttempt: lastAttempt, now: t)
            if wait > 0 {
                // Run it as soon as allowed instead of dropping the request.
                if pollTimer.map({ $0.fireDate.timeIntervalSince(t) > wait }) ?? true { schedule(after: wait) }
                return
            }
        }
        pollTimer?.invalidate()
        inFlight = true
        lastAttempt = t
        let source = self.source
        Task {
            let result: Result<UsageSnapshot, Error>
            do { result = .success(try await source.fetch()) } catch { result = .failure(error) }
            self.finish(result)
        }
    }

    /// Stop or restart polling. Resuming polls at once only if the last attempt is at least one
    /// interval old, otherwise when that interval is up.
    public func setPaused(_ value: Bool) {
        guard value != paused else { return }
        paused = value
        if value {
            pollTimer?.invalidate()
            pollTimer = nil
            return
        }
        let wait = RefreshPolicy.resumeWait(lastAttempt: lastAttempt, now: Date())
        if wait > 0 { schedule(after: wait) } else { refresh() }
    }

    public func dismissNotice() { state.notice = nil }

    private func finish(_ result: Result<UsageSnapshot, Error>) {
        inFlight = false
        now = Date()
        switch result {
        case .success(let snapshot):
            if let notice = tracker.observe(snapshot) { state.notice = notice }
            state.snapshot = snapshot
            state.status = .ok
            schedule(after: policy.delayAfterSuccess())
        case .failure(let error):
            switch error as? UsageError {
            case .rateLimited(let retryAfter):
                let delay = policy.delayAfterRateLimit(retryAfter: retryAfter)
                state.status = .rateLimited(until: now.addingTimeInterval(delay))
                schedule(after: delay)
            case .needsSetup(let message):
                // Re-check on a timer only when the source says the check is silent
                // (Claude: token not there yet). A denied Keychain prompt is never repeated by itself.
                state.status = .needsSetup(message)
                if let delay = source.setupRetryDelay(for: message) { schedule(after: delay) }
            case .needsLogin(let message):
                state.status = .needsLogin(message)
                schedule(after: RefreshPolicy.interval)
            case .failed(let message):
                state.status = .failed(message)
                schedule(after: RefreshPolicy.interval)
            case nil:
                state.status = .failed("알 수 없는 오류")
                schedule(after: RefreshPolicy.interval)
            }
        }
    }

    private func schedule(after delay: TimeInterval) {
        pollTimer?.invalidate()
        guard !paused else { pollTimer = nil; return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: max(1, delay), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }
}

import Foundation

/// One meter in the popover / desktop card.
public struct MeterModel: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var state: UsageStateWord
    public var level: UsageLevel
    public var remaining: Int
    /// `42분 후`; nil when the server gave no reset time.
    public var resetRelative: String?
    /// `오늘 19:16`.
    public var resetAbsolute: String?
}

/// A state callout at the top of the popover.
public struct Callout: Sendable, Equatable {
    public var title: String
    public var message: String
}

public enum PopoverAction: Sendable, Equatable {
    case refresh
    /// Open Claude Code / Codex so the user can log in.
    case openApp
}

/// Everything the popover shows, built purely from `UsageState`.
public struct PopoverContent: Sendable, Equatable {
    public var title: String
    public var plan: String
    public var notice: String?
    public var callout: Callout?
    /// `잔여 사용량` / `마지막으로 확인한 잔여 사용량`; nil when there are no meters.
    public var summary: String?
    public var meters: [MeterModel]
    public var extras: [String]
    /// `방금 확인`, `마지막 확인 8분 전`; empty when a callout already says it.
    public var footer: String
    public var buttonTitle: String
    public var buttonAction: PopoverAction
    public var buttonEnabled: Bool

    static func loginFallback(_ kind: AppKind) -> String {
        switch kind {
        case .claude: return "Claude Code에서 로그인하세요"
        case .codex: return "Codex에서 로그인하세요"
        case .agy: return "터미널에서 agy를 실행해 로그인하세요."
        }
    }

    static func setupFallback(_ kind: AppKind) -> String {
        switch kind {
        case .claude: return "사용량을 읽으려면 macOS 키체인 접근을 허용하세요."
        case .codex: return "Codex를 찾을 수 없습니다. ChatGPT 앱 또는 Codex CLI를 설치한 뒤 경로를 확인하세요."
        case .agy: return AgySource.notFound
        }
    }

    public static func make(_ state: UsageState, now: Date, calendar: Calendar = .current) -> PopoverContent {
        let name = state.kind.displayName
        let windows = WindowSelection.popover(state.kind, state.windows)
        let fresh = state.isFresh(now: now)
        let meters = windows.map { w in
            MeterModel(id: w.id, name: w.name, state: UsageStateWord(remaining: w.remainingPercent),
                       level: UsageLevel(remaining: w.remainingPercent), remaining: w.remainingPercent,
                       resetRelative: w.resetsAt.map { TimeText.relativeReset(to: $0, now: now) },
                       resetAbsolute: w.resetsAt.map { TimeText.absoluteReset($0, now: now, calendar: calendar) })
        }
        let lastCheck = state.snapshot.map { "마지막 확인 " + TimeText.ago($0.fetchedAt, now: now) }
        var footer = ""
        if fresh, let s = state.snapshot { footer = TimeText.lastChecked(s.fetchedAt, now: now) }

        var button = ("새로고침", PopoverAction.refresh, true)
        let callout: Callout?
        switch state.status {
        case .failed:
            callout = Callout(title: "조회 오류",
                              message: "사용량을 불러오지 못했습니다." + (lastCheck.map { "\n\($0)입니다." } ?? ""))
        case .rateLimited(let until):
            let wait = TimeText.duration(minutes: TimeText.minutes(until: until, now: now))
            callout = Callout(title: "요청 제한",
                              message: "요청 제한으로 \(wait) 후 자동 재시도합니다." + (lastCheck.map { "\n\($0)입니다." } ?? ""))
            button.2 = false
        case .needsLogin(let message):
            callout = Callout(title: "로그인 필요",
                              message: message.isEmpty ? loginFallback(state.kind) : message)
            // agy signs in inside the CLI, so the button opens Terminal.
            button = (state.kind == .agy ? "터미널 열기" : name + " 열기", .openApp, true)
        case .needsSetup(let message):
            callout = Callout(title: "처음 설정", message: message.isEmpty ? setupFallback(state.kind) : message)
            switch state.kind {
            case .claude: button.0 = "다시 확인"
            case .codex: button.0 = "Codex 찾기"
            case .agy: button.0 = "agy 찾기"
            }
        case .loading where state.snapshot == nil:
            callout = Callout(title: "확인 중", message: "사용량을 불러오는 중입니다.")
        case .ok where windows.isEmpty:
            callout = Callout(title: "한도 없음", message: "현재 응답에 표시할 사용량 한도가 없습니다.")
        default:
            callout = state.isStale(now: now)
                ? Callout(title: "업데이트 지연", message: (lastCheck ?? "마지막 확인 없음") + " · 새로운 사용량을 기다리는 중입니다.")
                : nil
        }

        return PopoverContent(
            title: name + " 사용량",
            plan: state.snapshot?.plan ?? "요금제 확인 중",
            notice: state.notice,
            callout: callout,
            summary: meters.isEmpty ? nil : (fresh ? "잔여 사용량" : "마지막으로 확인한 잔여 사용량"),
            meters: meters,
            extras: state.snapshot?.extras ?? [],
            footer: footer,
            buttonTitle: button.0, buttonAction: button.1, buttonEnabled: button.2)
    }
}

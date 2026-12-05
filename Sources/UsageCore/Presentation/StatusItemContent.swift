import Foundation

/// One row of the menu bar item.
public struct StatusRow: Sendable, Equatable {
    public var label: String
    public var remaining: Int
    public var level: UsageLevel
    /// `64%`, or the reset countdown (`42분`) for a low row at default width.
    public var value: String
}

/// What the menu bar item draws. Built purely from `UsageState`.
public struct StatusItemContent: Sendable, Equatable {
    public var rows: [StatusRow]
    /// Small text under the mark: a status glyph or `+N`.
    public var cue: String?
    /// Shown instead of rows when there is nothing to show: `로그인`, `설정`, `한도 없음`…
    public var word: String?
    public var accessibilityLabel: String

    public static func make(_ state: UsageState, narrow: Bool, now: Date) -> StatusItemContent {
        let windows = state.windows
        let (shown, hidden) = WindowSelection.menuBar(state.kind, windows, narrow: narrow)
        let fresh = state.isFresh(now: now)
        let rows = shown.map { w -> StatusRow in
            let r = w.remainingPercent
            var value = "\(r)%"
            if r <= 20, !narrow, fresh, let reset = w.resetsAt {
                value = TimeText.countdown(to: reset, now: now)
            }
            return StatusRow(label: w.shortLabel, remaining: r, level: UsageLevel(remaining: r), value: value)
        }
        let cue = state.statusGlyph(now: now) ?? (hidden > 0 ? "+\(hidden)" : nil)
        var word: String?
        if rows.isEmpty {
            switch state.status {
            case .needsLogin: word = "로그인"
            case .needsSetup: word = "설정"
            case .failed: word = "오류"
            case .rateLimited: word = "대기"
            case .loading: word = state.snapshot == nil ? "확인 중" : "한도 없음"
            case .ok: word = "한도 없음"
            }
        }
        // The label always describes the default-width pair, whatever the width.
        let full = WindowSelection.menuBar(state.kind, windows, narrow: false)
        return StatusItemContent(rows: rows, cue: cue, word: word,
                                 accessibilityLabel: accessibilityLabel(state, shown: full.rows, hidden: full.hidden, now: now))
    }

    /// `Claude 사용량, Max(5x), 5시간 64% 남음, 여유, 42분 후 초기화, 주간 전체 49% 남음, 주의, 2일 2시간 후 초기화`
    public static func accessibilityLabel(_ state: UsageState, shown: [UsageWindow], hidden: Int, now: Date) -> String {
        var parts = [state.kind.displayName + " 사용량"]
        if let plan = state.snapshot?.plan { parts.append(plan) }
        if let phrase = state.statusPhrase(now: now) { parts.append(phrase) }
        for w in shown {
            parts.append("\(w.name) \(w.remainingPercent)% 남음")
            parts.append(UsageStateWord(remaining: w.remainingPercent).word)
            if let reset = w.resetsAt { parts.append(TimeText.relativeReset(to: reset, now: now) + " 초기화") }
        }
        if hidden > 0 { parts.append("다른 한도 \(hidden)개") }
        return parts.joined(separator: ", ")
    }
}

import Foundation
import Testing
@testable import UsageCore

// Saturday 2026-12-05 18:34 in Seoul.
private let seoul: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Asia/Seoul")!
    return c
}()
private let now = seoul.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 18, minute: 34))!

private func win(_ id: String, _ remaining: Double, minutes: Double? = nil, short: String = "", name: String? = nil) -> UsageWindow {
    UsageWindow(id: id, name: name ?? id, shortLabel: short, usedPercent: 100 - remaining,
                resetsAt: minutes.map { now.addingTimeInterval($0 * 60) })
}

@Suite struct LevelTests {
    @Test func bandsByRemaining() {
        #expect(UsageLevel(remaining: 100) == .ok)
        #expect(UsageLevel(remaining: 51) == .ok)
        #expect(UsageLevel(remaining: 50) == .warn)
        #expect(UsageLevel(remaining: 21) == .warn)
        #expect(UsageLevel(remaining: 20) == .low)
        #expect(UsageLevel(remaining: 0) == .low)
    }

    @Test func stateWords() {
        #expect(UsageStateWord(remaining: 64).text == "여유")
        #expect(UsageStateWord(remaining: 49).text == "△ 주의")
        #expect(UsageStateWord(remaining: 14).text == "! 임박")
        #expect(UsageStateWord(remaining: 0).text == "× 소진")
    }
}

@Suite struct SelectionTests {
    @Test func claudePinsFiveHourAndWeekly() {
        let ws = [win("weekly-Sonnet", 5), win("weekly", 49), win("5h", 64)]
        let (rows, hidden) = WindowSelection.menuBar(.claude, ws, narrow: false)
        #expect(rows.map(\.id) == ["5h", "weekly"])
        #expect(hidden == 0)
    }

    @Test func claudeUltraPinsWeeklyAndFable() {
        let ws = [win("weekly-Fable", 73), win("weekly-Sonnet", 3), win("weekly", 38)]
        #expect(WindowSelection.menuBar(.claude, ws, narrow: false).rows.map(\.id) == ["weekly", "weekly-Fable"])
        #expect(WindowSelection.menuBar(.claude, ws, narrow: false).hidden == 0)
    }

    @Test func claudeNarrowShowsLessRemainingOfThePair() {
        let ws = [win("5h", 64), win("weekly", 49), win("weekly-Sonnet", 2)]
        #expect(WindowSelection.menuBar(.claude, ws, narrow: true).rows.map(\.id) == ["weekly"])
    }

    @Test func codexSortsAndCountsHidden() {
        let ws = [win("5h", 70, minutes: 42), win("weekly", 55, minutes: 3015), win("limit-x", 16, minutes: 4260)]
        let (rows, hidden) = WindowSelection.menuBar(.codex, ws, narrow: false)
        #expect(rows.map(\.id) == ["limit-x", "weekly"])
        #expect(hidden == 1)
        let narrow = WindowSelection.menuBar(.codex, ws, narrow: true)
        #expect(narrow.rows.map(\.id) == ["limit-x"])
        #expect(narrow.hidden == 2)
    }

    @Test func tiesPreferLaterResetThenId() {
        let ws = [win("b", 40, minutes: 10), win("a", 40, minutes: 10), win("c", 40, minutes: 100)]
        #expect(WindowSelection.sortedByUrgency(ws).map(\.id) == ["c", "a", "b"])
    }

    @Test func popoverOrder() {
        let ws = [win("weekly-Sonnet", 27), win("weekly", 49), win("5h", 64), win("weekly-Opus", 10)]
        #expect(WindowSelection.popover(.claude, ws).map(\.id) == ["5h", "weekly", "weekly-Opus", "weekly-Sonnet"])
        #expect(WindowSelection.popover(.codex, ws).map(\.id) == ["weekly-Opus", "weekly-Sonnet", "weekly", "5h"])
    }
}

@Suite struct TimeTextTests {
    @Test func countdown() {
        #expect(TimeText.countdown(to: now.addingTimeInterval(42 * 60), now: now) == "42분")
        #expect(TimeText.countdown(to: now.addingTimeInterval(41 * 60 + 5), now: now) == "42분")
        #expect(TimeText.countdown(to: now.addingTimeInterval(3 * 3600 + 600), now: now) == "3시간")
        #expect(TimeText.countdown(to: now.addingTimeInterval(4260 * 60), now: now) == "2일")
        #expect(TimeText.countdown(to: now.addingTimeInterval(-5), now: now) == "1분")
    }

    @Test func relative() {
        #expect(TimeText.relativeReset(to: now.addingTimeInterval(42 * 60), now: now) == "42분 후")
        #expect(TimeText.relativeReset(to: now.addingTimeInterval(3015 * 60), now: now) == "2일 2시간 후")
        #expect(TimeText.relativeReset(to: now.addingTimeInterval(4260 * 60), now: now) == "2일 23시간 후")
        #expect(TimeText.relativeReset(to: now.addingTimeInterval(65 * 60), now: now) == "1시간 5분 후")
        #expect(TimeText.relativeReset(to: now.addingTimeInterval(2880 * 60), now: now) == "2일 후")
    }

    @Test func absolute() {
        let at = { (d: Int, h: Int, m: Int) in seoul.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h, minute: m))! }
        #expect(TimeText.absoluteReset(at(5, 19, 16), now: now, calendar: seoul) == "오늘 19:16")
        #expect(TimeText.absoluteReset(at(6, 9, 0), now: now, calendar: seoul) == "내일 09:00")
        #expect(TimeText.absoluteReset(at(7, 17, 45), now: now, calendar: seoul) == "월요일 17:45")
        #expect(TimeText.absoluteReset(at(14, 17, 45), now: now, calendar: seoul) == "12월 14일 17:45")
    }

    @Test func lastChecked() {
        #expect(TimeText.lastChecked(now.addingTimeInterval(-20), now: now) == "방금 확인")
        #expect(TimeText.lastChecked(now.addingTimeInterval(-480), now: now) == "마지막 확인 8분 전")
    }
}

@Suite struct StatusItemTests {
    let max5x = UsageSnapshot(plan: "Max(5x)", windows: [
        win("5h", 64, minutes: 42, short: "5h", name: "5시간"),
        win("weekly", 49, minutes: 3015, short: "주", name: "주간 전체"),
        win("weekly-Sonnet", 27, minutes: 4260, short: "S", name: "주간 · Sonnet"),
    ], fetchedAt: now)

    @Test func accessibilityLabelMatchesDesign() {
        let c = StatusItemContent.make(UsageState(kind: .claude, snapshot: max5x, status: .ok), narrow: false, now: now)
        #expect(c.accessibilityLabel == "Claude 사용량, Max(5x), 5시간 64% 남음, 여유, 42분 후 초기화, 주간 전체 49% 남음, 주의, 2일 2시간 후 초기화")
        #expect(c.rows.map(\.value) == ["64%", "49%"])
        #expect(c.cue == nil)
    }

    @Test func lowRowShowsCountdownOnlyAtDefaultWidthWhenFresh() {
        let pro = UsageSnapshot(plan: "Pro", windows: [win("5h", 18, minutes: 42, short: "5h"), win("weekly", 68, minutes: 3015, short: "주")], fetchedAt: now)
        let fresh = UsageState(kind: .claude, snapshot: pro, status: .ok)
        #expect(StatusItemContent.make(fresh, narrow: false, now: now).rows.map(\.value) == ["42분", "68%"])
        #expect(StatusItemContent.make(fresh, narrow: true, now: now).rows.map(\.value) == ["18%"])
        let failed = UsageState(kind: .claude, snapshot: pro, status: .failed("x"))
        let c = StatusItemContent.make(failed, narrow: false, now: now)
        #expect(c.rows.map(\.value) == ["18%", "68%"])
        #expect(c.cue == "×")
    }

    @Test func codexOverflowCue() {
        let s = UsageSnapshot(plan: "pro", windows: [win("5h", 70, minutes: 42), win("weekly", 55, minutes: 3015), win("limit-x", 16, minutes: 4260)], fetchedAt: now)
        let c = StatusItemContent.make(UsageState(kind: .codex, snapshot: s, status: .ok), narrow: false, now: now)
        #expect(c.cue == "+1")
        #expect(c.rows.first?.value == "2일")
        #expect(c.accessibilityLabel.hasSuffix("다른 한도 1개"))
    }

    @Test func statusGlyphs() {
        let old = UsageSnapshot(plan: "Max(5x)", windows: max5x.windows, fetchedAt: now.addingTimeInterval(-480))
        #expect(StatusItemContent.make(UsageState(kind: .claude, snapshot: old, status: .ok), narrow: false, now: now).cue == "◷")
        #expect(StatusItemContent.make(UsageState(kind: .claude, snapshot: old, status: .rateLimited(until: now + 60)), narrow: false, now: now).cue == "Ⅱ")
        #expect(StatusItemContent.make(UsageState(kind: .claude, snapshot: max5x, status: .ok), narrow: false, now: now).cue == nil)
    }

    @Test func wordsWithoutData() {
        func word(_ status: SourceStatus, _ snapshot: UsageSnapshot? = nil) -> String? {
            StatusItemContent.make(UsageState(kind: .claude, snapshot: snapshot, status: status), narrow: false, now: now).word
        }
        #expect(word(.needsLogin("")) == "로그인")
        #expect(word(.needsSetup("")) == "설정")
        #expect(word(.ok, UsageSnapshot(plan: "Pro", windows: [], fetchedAt: now)) == "한도 없음")
    }
}

@Suite struct PopoverTests {
    @Test func meterAndFooter() {
        let s = UsageSnapshot(plan: nil, windows: [win("5h", 64, minutes: 42, name: "5시간")], fetchedAt: now)
        let p = PopoverContent.make(UsageState(kind: .claude, snapshot: s, status: .ok), now: now, calendar: seoul)
        #expect(p.plan == "요금제 확인 중")
        #expect(p.summary == "잔여 사용량")
        #expect(p.footer == "방금 확인")
        #expect(p.meters.first?.resetRelative == "42분 후")
        #expect(p.meters.first?.resetAbsolute == "오늘 19:16")
        #expect(p.callout == nil)
    }

    @Test func calloutsAndButtons() {
        let s = UsageSnapshot(plan: "Pro", windows: [win("5h", 64)], fetchedAt: now.addingTimeInterval(-480))
        let limited = PopoverContent.make(UsageState(kind: .claude, snapshot: s, status: .rateLimited(until: now + 120)), now: now)
        #expect(limited.callout?.title == "요청 제한")
        #expect(limited.callout?.message == "요청 제한으로 2분 후 자동 재시도합니다.\n마지막 확인 8분 전입니다.")
        #expect(limited.buttonEnabled == false)
        #expect(limited.summary == "마지막으로 확인한 잔여 사용량")

        let login = PopoverContent.make(UsageState(kind: .claude, status: .needsLogin("")), now: now)
        #expect(login.callout == Callout(title: "로그인 필요", message: "Claude Code에서 로그인하세요"))
        #expect(login.buttonTitle == "Claude 열기")
        #expect(login.buttonAction == .openApp)

        let setup = PopoverContent.make(UsageState(kind: .codex, status: .needsSetup("")), now: now)
        #expect(setup.callout?.title == "처음 설정")
        #expect(setup.buttonTitle == "Codex 찾기")

        let stale = PopoverContent.make(UsageState(kind: .claude, snapshot: s, status: .ok), now: now)
        #expect(stale.callout == Callout(title: "업데이트 지연", message: "마지막 확인 8분 전 · 새로운 사용량을 기다리는 중입니다."))
    }
}

@Suite struct ChangeTrackerTests {
    @Test func firstReadIsBaselineThenNoticesOnce() {
        var t = ChangeTracker()
        let max5x = UsageSnapshot(plan: "Max(5x)", windows: [win("5h", 64), win("weekly", 49)])
        let ultra = UsageSnapshot(plan: "Ultra", windows: [win("weekly", 38), win("weekly-Fable", 73)])
        #expect(t.observe(max5x) == nil)
        #expect(t.observe(max5x) == nil)
        #expect(t.observe(ultra) == "Ultra 요금제로 변경됨 · 한도 2개")
        #expect(t.observe(ultra) == nil)
    }

    @Test func windowSetChangeAndNilPlan() {
        var t = ChangeTracker()
        _ = t.observe(UsageSnapshot(plan: "pro", windows: [win("5h", 1), win("weekly", 1)]))
        #expect(t.observe(UsageSnapshot(plan: nil, windows: [win("5h", 1), win("weekly", 1)])) == nil)
        #expect(t.observe(UsageSnapshot(plan: "pro", windows: [win("weekly", 1)])) == "한도 1개로 변경됨")
        #expect(t.observe(UsageSnapshot(plan: "pro", windows: [])) == "표시할 한도가 0개로 변경됨")
    }
}

@Suite struct RefreshPolicyTests {
    @Test func backoff() {
        var p = RefreshPolicy()
        #expect(p.delayAfterRateLimit(retryAfter: nil) == 180)
        #expect(p.delayAfterRateLimit(retryAfter: nil) == 360)
        #expect(p.delayAfterRateLimit(retryAfter: 42) == 42)
        #expect(p.delayAfterRateLimit(retryAfter: nil) == 720)
        #expect(p.delayAfterRateLimit(retryAfter: nil) == 900)
        #expect(p.delayAfterSuccess() == 180)
        #expect(p.delayAfterRateLimit(retryAfter: 0) == 180)
    }

    @Test func manualLimit() {
        #expect(RefreshPolicy.manualWait(lastAttempt: nil, now: now) == 0)
        #expect(RefreshPolicy.manualWait(lastAttempt: now.addingTimeInterval(-10), now: now) == 20)
        #expect(RefreshPolicy.manualWait(lastAttempt: now.addingTimeInterval(-40), now: now) == 0)
    }
}

@Suite struct FixtureTests {
    @Test func presetsAndStates() async throws {
        let ultra = FixtureSource(kind: .claude, spec: "claude-ultra")
        #expect(try await ultra.fetch().windows.map(\.id) == ["weekly", "weekly-Fable"])
        // Preset for the other app falls back to this app's default.
        #expect(FixtureSource(kind: .codex, spec: "claude-ultra").snapshot.plan == "plus")
        let err = FixtureSource(kind: .claude, spec: "error")
        #expect(err.seed?.plan == "Max(5x)")
        await #expect(throws: UsageError.failed("사용량을 불러오지 못했습니다.")) { try await err.fetch() }
        var t = ChangeTracker()
        let changed = FixtureSource(kind: .claude, spec: "changed")
        _ = t.observe(changed.seed!)
        #expect(t.observe(changed.snapshot) == "Ultra 요금제로 변경됨 · 한도 2개")
    }
}

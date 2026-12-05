import Foundation

/// Korean time phrases used across the UI.
public enum TimeText {
    /// Whole minutes until `date`, rounded up, at least 1.
    static func minutes(until date: Date, now: Date) -> Int {
        max(1, Int((date.timeIntervalSince(now) / 60).rounded(.up)))
    }

    /// Menu bar countdown, one unit: `42분`, `3시간`, `2일`.
    public static func countdown(to date: Date, now: Date) -> String {
        let m = minutes(until: date, now: now)
        if m >= 1440 { return "\(m / 1440)일" }
        if m >= 60 { return "\(m / 60)시간" }
        return "\(m)분"
    }

    /// Duration in up to two units without a suffix: `42분`, `1시간 5분`, `2일 2시간`.
    public static func duration(minutes m: Int) -> String {
        let days = m / 1440, hours = m % 1440 / 60, mins = m % 60
        if days > 0 { return hours > 0 ? "\(days)일 \(hours)시간" : "\(days)일" }
        if hours > 0 { return mins > 0 ? "\(hours)시간 \(mins)분" : "\(hours)시간" }
        return "\(max(1, mins))분"
    }

    /// `42분 후`, `2일 2시간 후`.
    public static func relativeReset(to date: Date, now: Date) -> String {
        duration(minutes: minutes(until: date, now: now)) + " 후"
    }

    /// `오늘 19:16`, `내일 09:00`, `월요일 17:45` (within a week), else `12월 14일 17:45`.
    public static func absoluteReset(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        var cal = calendar
        cal.locale = Locale(identifier: "ko_KR")
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: date)).day ?? 0
        let format: String
        switch days {
        case 0: format = "'오늘' HH:mm"
        case 1: format = "'내일' HH:mm"
        case 2...6: format = "EEEE HH:mm"
        default: format = "M월 d일 HH:mm"
        }
        let f = DateFormatter()
        f.calendar = cal
        f.locale = cal.locale
        f.timeZone = cal.timeZone
        f.dateFormat = format
        return f.string(from: date)
    }

    /// `방금`, `8분 전`, `3시간 전`, `2일 전`.
    public static func ago(_ date: Date, now: Date) -> String {
        let s = now.timeIntervalSince(date)
        if s < 60 { return "방금" }
        let m = Int(s / 60)
        if m < 60 { return "\(m)분 전" }
        if m < 1440 { return "\(m / 60)시간 전" }
        return "\(m / 1440)일 전"
    }

    /// Footer: `방금 확인`, `마지막 확인 8분 전`.
    public static func lastChecked(_ date: Date, now: Date) -> String {
        let a = ago(date, now: now)
        return a == "방금" ? "방금 확인" : "마지막 확인 " + a
    }
}

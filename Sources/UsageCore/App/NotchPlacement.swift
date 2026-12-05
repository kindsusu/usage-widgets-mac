import AppKit

/// Where the menu bar item lives: the normal status item on the right, or a small panel left of the notch.
enum Placement: String, Sendable {
    case right
    case notchLeft

    /// `USAGE_PLACEMENT` / saved value. Accepts `left` as a short form.
    init?(setting: String?) {
        switch setting?.lowercased() {
        case "right": self = .right
        case "left", "notchleft": self = .notchLeft
        default: return nil
        }
    }
}

/// Pure geometry for the left-of-notch panel. No AppKit state, so it can be unit-tested.
enum NotchLayout {
    /// Space between the notch and the nearest panel, and between two panels.
    static let gap: CGFloat = 6

    /// What the layout needs to know about one display.
    struct Screen: Equatable {
        var frame: CGRect
        var visibleFrame: CGRect
        /// Width of `NSScreen.auxiliaryTopLeftArea` (screen left edge → notch). nil = no notch.
        var leftAreaWidth: CGFloat?
        var safeAreaTop: CGFloat
        var builtIn: Bool
    }

    /// The display to use: one with a notch, the built-in one first. nil = fall back to the status item.
    static func notchScreen(_ screens: [Screen]) -> Screen? {
        let notched = screens.filter { ($0.leftAreaWidth ?? 0) > 0 }
        return notched.first(where: \.builtIn) ?? notched.first
    }

    /// Menu bar height: the strip above the visible frame. When that is 0 (menu bar auto-hides, or a
    /// full-screen space), use the notch height so the panel still lines up with the notch.
    static func menuBarHeight(_ screen: Screen) -> CGFloat {
        let strip = screen.frame.maxY - screen.visibleFrame.maxY
        if strip > 0 { return strip }
        return screen.safeAreaTop > 0 ? screen.safeAreaTop : 24
    }

    /// How far left of the nearest slot this app sits. Claude always takes the slot next to the notch.
    /// Codex moves one slot left when Claude is running in left mode (`claudeLeftWidth` != nil).
    static func slotOffset(for kind: AppKind, claudeLeftWidth: CGFloat?) -> CGFloat {
        guard kind == .codex, let width = claudeLeftWidth, width > 0 else { return 0 }
        return width + gap
    }

    /// Panel frame in global screen coordinates (origin bottom-left): the full menu bar height,
    /// right edge `gap` pt left of the notch (minus the slot offset).
    static func panelFrame(screen: Screen, width: CGFloat, slotOffset: CGFloat) -> CGRect? {
        guard let left = screen.leftAreaWidth, left > 0 else { return nil }
        let height = menuBarHeight(screen)
        let notchX = screen.frame.minX + left
        return CGRect(x: notchX - gap - slotOffset - width, y: screen.frame.maxY - height, width: width, height: height)
    }

    /// Panel x while it is ⌘-dragged: follows the mouse, kept inside the screen.
    static func dragOriginX(start: CGFloat, delta: CGFloat, width: CGFloat, screen: Screen) -> CGFloat {
        min(max(start + delta, screen.frame.minX), screen.frame.maxX - width)
    }

    /// Where a ⌘-dragged panel lands. Its centre on or past the notch's left edge means "move me to the
    /// right side" (the normal status item); anywhere else snaps it back to its slot left of the notch.
    static func dropPlacement(panelMidX: CGFloat, screen: Screen) -> Placement {
        guard let left = screen.leftAreaWidth, left > 0 else { return .right }
        return panelMidX >= screen.frame.minX + left ? .right : .notchLeft
    }
}

/// State both apps publish so they can stack left of the notch without overlapping.
/// Stored in a shared UserDefaults suite, one set of keys per app; a distributed notification tells the
/// other app to re-read it.
enum SharedPlacement {
    static let suiteName = "com.kindsusu.usagebar.shared"
    static let changed = Notification.Name("com.kindsusu.usagebar.placementChanged")

    /// One app's published state. `leftActive` = its panel is currently shown left of the notch.
    struct Entry: Equatable {
        var leftActive: Bool
        var width: CGFloat
        var pid: Int32
    }

    static func keys(_ kind: AppKind) -> (active: String, width: String, pid: String) {
        ("\(kind.rawValue).leftActive", "\(kind.rawValue).width", "\(kind.rawValue).pid")
    }

    static func encode(_ entry: Entry, for kind: AppKind) -> [String: Any] {
        let k = keys(kind)
        return [k.active: entry.leftActive, k.width: Double(entry.width), k.pid: Int(entry.pid)]
    }

    static func decode(_ values: [String: Any], for kind: AppKind) -> Entry? {
        let k = keys(kind)
        guard let active = values[k.active] as? Bool, let pid = values[k.pid] as? Int else { return nil }
        let width = (values[k.width] as? Double) ?? 0
        return Entry(leftActive: active, width: CGFloat(width), pid: Int32(pid))
    }

    /// Width Codex must leave for Claude, or nil when Claude is not running in left mode.
    /// `isRunning` checks the published pid (injected for tests).
    static func claudeLeftWidth(_ values: [String: Any], isRunning: (Int32) -> Bool) -> CGFloat? {
        guard let e = decode(values, for: .claude), e.leftActive, e.width > 0, e.pid > 0, isRunning(e.pid) else { return nil }
        return e.width
    }

    // MARK: Store (impure)

    static var store: UserDefaults? { UserDefaults(suiteName: suiteName) }

    static func publish(_ entry: Entry, for kind: AppKind) {
        guard let store else { return }
        for (key, value) in encode(entry, for: kind) { store.set(value, forKey: key) }
        CFPreferencesAppSynchronize(suiteName as CFString)
        DistributedNotificationCenter.default().postNotificationName(
            changed, object: kind.rawValue, userInfo: nil, deliverImmediately: true)
    }

    static func read() -> [String: Any] {
        CFPreferencesAppSynchronize(suiteName as CFString)
        return store?.dictionaryRepresentation() ?? [:]
    }

    /// The pid is alive and (when Launch Services knows it) runs this app's executable, so a stale pid
    /// reused after a crash or reboot does not count.
    static func isRunning(_ pid: Int32, kind: AppKind) -> Bool {
        guard pid > 0, pid != getpid(), kill(pid, 0) == 0 || errno == EPERM else { return false }
        guard let app = NSRunningApplication(processIdentifier: pid) else { return true }
        let exe = kind == .claude ? "ClaudeUsageBar" : "CodexUsageBar"
        return app.executableURL?.lastPathComponent == exe
    }
}

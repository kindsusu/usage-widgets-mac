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
        slotOffset(for: kind, leftWidths: claudeLeftWidth.map { [.claude: $0] } ?? [:])
    }

    /// General rule for any number of apps: stack in `AppKind.allCases` order (Claude, Codex, agy), each
    /// app leaving room for every earlier app that is currently shown left of the notch.
    static func slotOffset(for kind: AppKind, leftWidths: [AppKind: CGFloat]) -> CGFloat {
        var offset: CGFloat = 0
        for other in AppKind.allCases {
            if other == kind { break }
            if let w = leftWidths[other], w > 0 { offset += w + gap }
        }
        return offset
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

/// State the apps publish so they can stack left of the notch without overlapping.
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
        leftEntries(values, before: .codex) { _, pid in isRunning(pid) }[.claude]?.width
    }

    /// Apps ahead of `kind` in the stacking order that are running in left mode now.
    static func leftEntries(_ values: [String: Any], before kind: AppKind,
                            isRunning: (AppKind, Int32) -> Bool) -> [AppKind: Entry] {
        var out: [AppKind: Entry] = [:]
        for other in AppKind.allCases {
            if other == kind { break }
            guard let e = decode(values, for: other), e.leftActive, e.width > 0, e.pid > 0, isRunning(other, e.pid) else { continue }
            out[other] = e
        }
        return out
    }

    /// Whether this process may write `kind`'s entry: not while another live instance of the same app owns it.
    /// A second instance (a snapshot or fixture run of the installed binary, 2026-12-13) used to overwrite the
    /// entry with its own pid and leave `leftActive = false` on exit, so the real widgets piled up in one slot.
    static func mayPublish(_ values: [String: Any], for kind: AppKind, pid: Int32,
                           isRunning: (AppKind, Int32) -> Bool) -> Bool {
        guard let owner = decode(values, for: kind), owner.pid > 0, owner.pid != pid else { return true }
        return !isRunning(kind, owner.pid)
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

    /// A service can reuse a widget's PID after reboot. Only a matching executable owns the slot.
    static func isRunning(_ pid: Int32, kind: AppKind) -> Bool {
        guard pid > 0, pid != getpid() else { return false }

        // Works before Launch Services registers the app and for menu bar helpers without an app record.
        var path = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN)) // PROC_PIDPATHINFO_MAXSIZE
        let length = proc_pidpath(pid, &path, UInt32(path.count))
        if length > 0 {
            let executable = String(decoding: path.prefix(Int(length)), as: UTF8.self)
            return executable.hasSuffix("/" + kind.executableName)
        }

        // If the kernel path is unavailable, require positive identification here too.
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return false }
        return app.executableURL?.lastPathComponent == kind.executableName
    }
}

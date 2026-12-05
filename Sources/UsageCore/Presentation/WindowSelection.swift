import Foundation

/// Which windows go where. Pure functions of the returned window list.
public enum WindowSelection {
    /// Most urgent first: remaining ascending, then later reset first, then id.
    public static func sortedByUrgency(_ windows: [UsageWindow]) -> [UsageWindow] {
        windows.sorted { a, b in
            if a.remainingPercent != b.remainingPercent { return a.remainingPercent < b.remainingPercent }
            let ra = a.resetsAt ?? .distantPast, rb = b.resetsAt ?? .distantPast
            if ra != rb { return ra > rb }
            return a.id < b.id
        }
    }

    /// Claude's fixed pair: `5h` + `weekly` when a 5h window exists, else `weekly` + `weekly-Fable`.
    public static func claudePinned(_ windows: [UsageWindow]) -> [UsageWindow] {
        let byId = { (id: String) in windows.first { $0.id == id } }
        let ids = byId("5h") != nil ? ["5h", "weekly"] : ["weekly", "weekly-Fable"]
        return ids.compactMap(byId)
    }

    /// Rows for the menu bar item and the number of windows left out (`+N`, Codex only).
    public static func menuBar(_ kind: AppKind, _ windows: [UsageWindow], narrow: Bool) -> (rows: [UsageWindow], hidden: Int) {
        switch kind {
        case .claude:
            let pinned = claudePinned(windows)
            if narrow, let least = pinned.min(by: { $0.remainingPercent < $1.remainingPercent }) {
                return ([least], 0)
            }
            return (pinned, 0)
        case .codex:
            let rows = Array(sortedByUrgency(windows).prefix(narrow ? 1 : 2))
            return (rows, windows.count - rows.count)
        }
    }

    /// Popover order: Claude = the menu bar pair first, then the rest by urgency; Codex = by urgency.
    public static func popover(_ kind: AppKind, _ windows: [UsageWindow]) -> [UsageWindow] {
        guard kind == .claude else { return sortedByUrgency(windows) }
        let pinned = claudePinned(windows)
        let pinnedIds = Set(pinned.map(\.id))
        return pinned + sortedByUrgency(windows.filter { !pinnedIds.contains($0.id) })
    }
}

import Foundation
import Testing
@testable import UsageCore

/// MacBook Pro 14/16 geometry measured on this Mac: 1728×1117, menu bar 33 pt, notch from x=771.5 to 956.5.
private let builtIn = NotchLayout.Screen(
    frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
    visibleFrame: CGRect(x: 0, y: 90, width: 1728, height: 994),
    leftAreaWidth: 771.5, safeAreaTop: 32, builtIn: true)

private let external = NotchLayout.Screen(
    frame: CGRect(x: 1728, y: 0, width: 2560, height: 1440),
    visibleFrame: CGRect(x: 1728, y: 0, width: 2560, height: 1415),
    leftAreaWidth: nil, safeAreaTop: 0, builtIn: false)

@Suite struct NotchPlacementTests {
    @Test func placementSetting() {
        #expect(Placement(setting: "left") == .notchLeft)
        #expect(Placement(setting: "notchLeft") == .notchLeft)
        #expect(Placement(setting: "RIGHT") == .right)
        #expect(Placement(setting: nil) == nil)
        #expect(Placement(setting: "middle") == nil)
    }

    @Test func picksNotchedBuiltInScreen() {
        #expect(NotchLayout.notchScreen([external, builtIn]) == builtIn)
        #expect(NotchLayout.notchScreen([external]) == nil)
        #expect(NotchLayout.notchScreen([]) == nil)
        var otherNotched = builtIn
        otherNotched.builtIn = false
        otherNotched.frame.origin.x = -1728
        #expect(NotchLayout.notchScreen([otherNotched, builtIn]) == builtIn)
        #expect(NotchLayout.notchScreen([otherNotched]) == otherNotched)
    }

    @Test func menuBarHeight() {
        #expect(NotchLayout.menuBarHeight(builtIn) == 33)
        // Auto-hidden menu bar / full-screen space: no strip above the visible frame → notch height.
        var hidden = builtIn
        hidden.visibleFrame = CGRect(x: 0, y: 90, width: 1728, height: 1027)
        #expect(NotchLayout.menuBarHeight(hidden) == 32)
        hidden.safeAreaTop = 0
        #expect(NotchLayout.menuBarHeight(hidden) == 24)
    }

    @Test func frameNearestTheNotch() {
        let f = NotchLayout.panelFrame(screen: builtIn, width: 98, slotOffset: 0)
        #expect(f == CGRect(x: 771.5 - 6 - 98, y: 1084, width: 98, height: 33))
        #expect(f!.maxX < 771.5)
        #expect(f!.minY == builtIn.visibleFrame.maxY && f!.maxY == builtIn.frame.maxY)
        let narrow = NotchLayout.panelFrame(screen: builtIn, width: 56, slotOffset: 0)
        #expect(narrow == CGRect(x: 709.5, y: 1084, width: 56, height: 33))
    }

    @Test func frameOnScreenNotAtOrigin() {
        // Built-in display to the left of a primary external: x is relative to that screen's left edge.
        var moved = builtIn
        moved.frame.origin = CGPoint(x: -1728, y: 200)
        moved.visibleFrame.origin = CGPoint(x: -1728, y: 290)
        let f = NotchLayout.panelFrame(screen: moved, width: 98, slotOffset: 0)
        #expect(f == CGRect(x: -1728 + 667.5, y: 1284, width: 98, height: 33))
    }

    @Test func dragStaysOnScreen() {
        #expect(NotchLayout.dragOriginX(start: 667.5, delta: 40, width: 98, screen: builtIn) == 707.5)
        #expect(NotchLayout.dragOriginX(start: 667.5, delta: -2000, width: 98, screen: builtIn) == 0)
        #expect(NotchLayout.dragOriginX(start: 667.5, delta: 5000, width: 98, screen: builtIn) == CGFloat(1630))
    }

    @Test func dropPastTheNotchMovesRight() {
        // Centre left of the notch's left edge (771.5): back to the slot. On or past it: right side.
        #expect(NotchLayout.dropPlacement(panelMidX: 716.5, screen: builtIn) == .notchLeft)
        #expect(NotchLayout.dropPlacement(panelMidX: 771.4, screen: builtIn) == .notchLeft)
        #expect(NotchLayout.dropPlacement(panelMidX: 771.5, screen: builtIn) == .right)
        #expect(NotchLayout.dropPlacement(panelMidX: 1200, screen: builtIn) == .right)
        var moved = builtIn
        moved.frame.origin.x = -1728
        #expect(NotchLayout.dropPlacement(panelMidX: -1728 + 700, screen: moved) == .notchLeft)
        #expect(NotchLayout.dropPlacement(panelMidX: -1728 + 800, screen: moved) == .right)
    }

    @Test func noFrameWithoutNotch() {
        #expect(NotchLayout.panelFrame(screen: external, width: 98, slotOffset: 0) == nil)
    }

    @Test func slotRule() {
        // Claude always sits next to the notch.
        #expect(NotchLayout.slotOffset(for: .claude, claudeLeftWidth: nil) == 0)
        #expect(NotchLayout.slotOffset(for: .claude, claudeLeftWidth: 98) == 0)
        // Codex goes left of Claude only when Claude is there.
        #expect(NotchLayout.slotOffset(for: .codex, claudeLeftWidth: nil) == 0)
        #expect(NotchLayout.slotOffset(for: .codex, claudeLeftWidth: 98) == 104)
        #expect(NotchLayout.slotOffset(for: .codex, claudeLeftWidth: 56) == 62)

        let claude = NotchLayout.panelFrame(screen: builtIn, width: 56, slotOffset: 0)!
        let codex = NotchLayout.panelFrame(screen: builtIn, width: 98,
                                           slotOffset: NotchLayout.slotOffset(for: .codex, claudeLeftWidth: 56))!
        #expect(!codex.intersects(claude))
        #expect(claude.minX - codex.maxX == NotchLayout.gap)
    }

    @Test func threeAppStacking() {
        // agy sits left of whichever of Claude / Codex are there.
        #expect(NotchLayout.slotOffset(for: .agy, leftWidths: [:]) == 0)
        #expect(NotchLayout.slotOffset(for: .agy, leftWidths: [.claude: 98]) == 104)
        #expect(NotchLayout.slotOffset(for: .agy, leftWidths: [.codex: 56]) == 62)
        #expect(NotchLayout.slotOffset(for: .agy, leftWidths: [.claude: 98, .codex: 56]) == 166)
        // Earlier apps never move for later ones.
        #expect(NotchLayout.slotOffset(for: .codex, leftWidths: [.claude: 98, .agy: 56]) == 104)
        #expect(NotchLayout.slotOffset(for: .claude, leftWidths: [.codex: 98, .agy: 56]) == 0)

        let claude = NotchLayout.panelFrame(screen: builtIn, width: 98, slotOffset: 0)!
        let codex = NotchLayout.panelFrame(screen: builtIn, width: 56,
                                           slotOffset: NotchLayout.slotOffset(for: .codex, leftWidths: [.claude: 98]))!
        let agy = NotchLayout.panelFrame(screen: builtIn, width: 98,
                                         slotOffset: NotchLayout.slotOffset(for: .agy, leftWidths: [.claude: 98, .codex: 56]))!
        #expect(!agy.intersects(codex) && !agy.intersects(claude))
        #expect(codex.minX - agy.maxX == NotchLayout.gap)
    }

    @Test func reusedPIDCannotBlockRegistrationOrReserveSpace() throws {
        // A login service can inherit yesterday's widget PID without being a Launch Services app.
        let service = Process()
        service.executableURL = URL(fileURLWithPath: "/bin/sleep")
        service.arguments = ["20"]
        try service.run()
        defer {
            if service.isRunning { service.terminate() }
            service.waitUntilExit()
        }
        let pid = service.processIdentifier
        try #require(pid > 0 && service.isRunning)
        let running = { (kind: AppKind, pid: Int32) in SharedPlacement.isRunning(pid, kind: kind) }
        for active in [false, true] {  // clean shutdown or crash
            let stale = SharedPlacement.encode(.init(leftActive: active, width: 98, pid: pid), for: .claude)
            #expect(SharedPlacement.mayPublish(stale, for: .claude, pid: getpid(), isRunning: running))
            #expect(SharedPlacement.leftEntries(stale, before: .codex, isRunning: running).isEmpty)
        }
    }

    @Test func secondInstanceDoesNotTakeOverTheEntry() {
        let owned = SharedPlacement.encode(.init(leftActive: true, width: 98, pid: 100), for: .codex)
        // A snapshot / fixture run of Codex (pid 200) while the real one (pid 100) is alive: hands off.
        #expect(!SharedPlacement.mayPublish(owned, for: .codex, pid: 200) { kind, pid in kind == .codex && pid == 100 })
        // The owner itself, a dead owner (quit, crash, update relaunch) and a first run may write.
        #expect(SharedPlacement.mayPublish(owned, for: .codex, pid: 100) { _, _ in true })
        #expect(SharedPlacement.mayPublish(owned, for: .codex, pid: 200) { _, _ in false })
        #expect(SharedPlacement.mayPublish([:], for: .codex, pid: 200) { _, _ in true })
        // Another app's entry is not this app's business.
        #expect(SharedPlacement.mayPublish(owned, for: .agy, pid: 200) { _, _ in true })
    }

    @Test func leftEntriesOnlyAheadAndRunning() {
        var values = SharedPlacement.encode(.init(leftActive: true, width: 98, pid: 100), for: .claude)
        values.merge(SharedPlacement.encode(.init(leftActive: true, width: 56, pid: 200), for: .codex)) { a, _ in a }
        values.merge(SharedPlacement.encode(.init(leftActive: true, width: 98, pid: 300), for: .agy)) { a, _ in a }
        #expect(Set(SharedPlacement.leftEntries(values, before: .agy) { _, _ in true }.keys) == [.claude, .codex])
        #expect(Set(SharedPlacement.leftEntries(values, before: .codex) { _, _ in true }.keys) == [.claude])
        #expect(SharedPlacement.leftEntries(values, before: .claude) { _, _ in true }.isEmpty)
        #expect(Set(SharedPlacement.leftEntries(values, before: .agy) { _, pid in pid != 100 }.keys) == [.codex])
    }

    @Test func sharedStateRoundTrip() {
        let entry = SharedPlacement.Entry(leftActive: true, width: 56, pid: 4242)
        let values = SharedPlacement.encode(entry, for: .claude)
        #expect(values["claude.leftActive"] as? Bool == true)
        #expect(SharedPlacement.decode(values, for: .claude) == entry)
        #expect(SharedPlacement.decode(values, for: .codex) == nil)
    }

    @Test func claudeWidthNeedsLeftModeAndRunningProcess() {
        let on = SharedPlacement.encode(.init(leftActive: true, width: 98, pid: 100), for: .claude)
        let off = SharedPlacement.encode(.init(leftActive: false, width: 98, pid: 100), for: .claude)
        let codexOnly = SharedPlacement.encode(.init(leftActive: true, width: 98, pid: 200), for: .codex)
        #expect(SharedPlacement.claudeLeftWidth(on) { $0 == 100 } == 98)
        #expect(SharedPlacement.claudeLeftWidth(on) { _ in false } == nil)   // quit or crashed
        #expect(SharedPlacement.claudeLeftWidth(off) { _ in true } == nil)
        #expect(SharedPlacement.claudeLeftWidth(codexOnly) { _ in true } == nil)
        #expect(SharedPlacement.claudeLeftWidth([:]) { _ in true } == nil)
    }
}

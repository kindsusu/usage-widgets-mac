import AppKit
import SwiftUI
import Combine
import ServiceManagement

/// Entry point shared by all the apps.
///
/// Environment overrides (for screenshots and checks):
/// - `USAGE_FIXTURE`: canned data instead of `source`, see `FixtureSource`.
/// - `USAGE_WIDTH=narrow|default`: menu bar width for this run (not saved).
/// - `USAGE_POPOVER=1`: open the popover right after launch.
/// - `USAGE_CARD=1`: show the desktop card for this run (not saved).
/// - `USAGE_PLACEMENT=left|right`: menu bar placement for this run (not saved); prints the panel frame on each change.
/// - `USAGE_COMPANION=0|1`: "앱 켤 때만 표시" for this run (not saved).
/// - `USAGE_COMPANION_ID=<bundle id>`: use another app as the companion (checks, e.g. `com.apple.TextEdit`).
/// - `USAGE_SNAPSHOT=<dir>`: write item/popover PNGs (light + dark) to `<dir>` after 1.5 s, then quit.
/// - `USAGE_SNAPSHOT_DELAY=<seconds>`: wait this long instead of 1.5 s before writing the snapshot.
/// - `USAGE_UPDATE=0`: no auto-update checks this run (fixture and snapshot runs never check either).
/// - `USAGE_UPDATE_BASE=<url>`: release base instead of `https://github.com/kindsusu/usage-widgets-mac`
///   (http only for localhost / 127.0.0.1), for testing the updater against a local server.
public enum UsageBarApp {
    @MainActor private static var delegate: AppDelegate?

    @MainActor
    public static func run(source: any UsageSource) {
        let env = ProcessInfo.processInfo.environment
        let controller: UsageController
        if let spec = env["USAGE_FIXTURE"], !spec.isEmpty {
            let fixture = FixtureSource(kind: source.kind, spec: spec)
            controller = UsageController(source: fixture)
            if let seed = fixture.seed { controller.seed(seed) }
        } else {
            controller = UsageController(source: source)
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate(controller: controller, env: env)
        self.delegate = delegate
        app.delegate = delegate
        app.run()
    }
}

/// UserDefaults-backed settings.
enum Settings {
    static let widthKey = "menuBarWidth"   // "default" | "narrow"
    static let cardKey = "showDesktopCard"
    static let placementKey = "placement"   // "right" | "notchLeft"
    static let companionKey = "showOnlyWithApp"
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSMenuDelegate {
    private let controller: UsageController
    private let env: [String: String]
    private var kind: AppKind { controller.state.kind }
    private var statusItem: NSStatusItem!
    private var itemView: StatusItemView!
    private let popover = NSPopover()
    private var card: DesktopCard?
    private var cancellables = Set<AnyCancellable>()
    private var narrowOverride: Bool?
    private var cardOverride: Bool?
    private var placementOverride: Placement?
    /// Left-of-notch panel; created the first time left mode is used.
    private var notch: NotchPanel?
    /// Panel frame when a ⌘-drag began; non-nil while dragging, so re-placement leaves the panel alone.
    private var dragStartFrame: NSRect?
    private var panelItemView: StatusItemView?
    /// The panel is on screen (left mode and a notched display); the status item is then hidden.
    private var leftActive = false
    private var lastPublished: SharedPlacement.Entry?
    private var placementWork: DispatchWorkItem?
    private var termSource: DispatchSourceSignal?
    /// Exit watchers for the other widgets ahead of this one left of the notch, by pid.
    private var peerWatches: [Int32: DispatchSourceProcess] = [:]
    private var appearanceWatch: NSKeyValueObservation?
    private var companionOverride: Bool?
    private var updater: AutoUpdater?
    /// Reopened by hand while the companion app was closed: show until the companion next launches or quits.
    private var forcedShown = false

    init(controller: UsageController, env: [String: String]) {
        self.controller = controller
        self.env = env
        if let w = env["USAGE_WIDTH"] { narrowOverride = (w == "narrow") }
        if env["USAGE_CARD"] == "1" { cardOverride = true }
        placementOverride = Placement(setting: env["USAGE_PLACEMENT"])
        if let c = env["USAGE_COMPANION"] { companionOverride = (c == "1") }
        // Snapshots and fixture runs always show.
        if env["USAGE_SNAPSHOT"] != nil || env["USAGE_FIXTURE"] != nil { companionOverride = companionOverride ?? false }
    }

    private var companionOnly: Bool { companionOverride ?? UserDefaults.standard.bool(forKey: Settings.companionKey) }
    private var companionIDs: Set<String> {
        if let id = env["USAGE_COMPANION_ID"], !id.isEmpty { return [id] }
        return Companion.bundleIDs(for: kind)
    }
    private var companionRunning: Bool {
        Companion.isRunning(companionIDs, runningBundleIDs: NSWorkspace.shared.runningApplications.map(\.bundleIdentifier))
    }
    /// Hidden everywhere (menu bar, notch panel, desktop card) with polling paused.
    private var hiddenForCompanion: Bool {
        Companion.hidden(enabled: companionOnly, companionRunning: companionRunning, forcedShown: forcedShown)
    }

    private var narrow: Bool {
        narrowOverride ?? (UserDefaults.standard.string(forKey: Settings.widthKey) == "narrow")
    }
    private var cardEnabled: Bool { cardOverride ?? UserDefaults.standard.bool(forKey: Settings.cardKey) }
    private var placement: Placement {
        placementOverride ?? Placement(setting: UserDefaults.standard.string(forKey: Settings.placementKey)) ?? .right
    }
    private var itemWidth: CGFloat { narrow ? StatusItemView.narrowWidth : StatusItemView.defaultWidth }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()

        statusItem = NSStatusBar.system.statusItem(withLength: itemWidth)
        let button = statusItem.button!
        itemView = StatusItemView(kind: kind, content: currentContent(), narrow: narrow)
        itemView.onAppearanceChange = { [weak self] in self?.syncPanelAppearance() }
        // In left mode the status item is hidden, so the panel follows the system appearance instead.
        appearanceWatch = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.syncPanelAppearance() } }
        }
        itemView.frame = button.bounds
        itemView.autoresizingMask = [.width, .height]
        button.addSubview(itemView)
        button.target = self
        button.action = #selector(statusItemClicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])

        let host = NSHostingController(rootView: UsagePanelView(
            controller: controller,
            onMenu: { [weak self] in self?.showMenuAtMouse() },
            onClose: { [weak self] in self?.popover.performClose(nil) },
            onOpenApp: { [weak self] in self?.openSourceApp() }))
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self

        controller.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateItem() }
            .store(in: &cancellables)

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.controller.refresh()
                self?.schedulePlacement()
            }
        }
        observePlacementTriggers()
        observeCompanion()
        // `pkill` (make install) sends SIGTERM: quit normally so the left-of-notch slot is released.
        signal(SIGTERM, SIG_IGN)
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term.setEventHandler { NSApp.terminate(nil) }
        term.resume()
        termSource = term

        // "앱 켤 때만 표시" needs the widget to start at login (set with `defaults write` or an older build).
        if companionOnly, companionOverride == nil, SMAppService.mainApp.status != .enabled { setLogin(true) }
        controller.setPaused(hiddenForCompanion)
        controller.start()
        updateItem()
        updatePlacement()
        if cardEnabled, !hiddenForCompanion { setCard(visible: true) }
        // Release-gated self-update: inert outside an installed .app and in fixture/snapshot runs.
        let updater = AutoUpdater(env: env)
        self.updater = updater
        updater.start()
        if let dir = env["USAGE_SNAPSHOT"], !dir.isEmpty {
            // USAGE_SNAPSHOT_DELAY: wait longer for a real (non-fixture) read, e.g. agy takes ~5 s.
            let delay = env["USAGE_SNAPSHOT_DELAY"].flatMap(Double.init) ?? 1.5
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                if let w = self.statusItem.button?.window {
                    print("status item window: \(w.frame) visible=\(w.isVisible) onScreen=\(w.occlusionState.contains(.visible)) button=\(self.statusItem.button!.bounds.size) view=\(self.itemView.frame.size)")
                }
                self.printPlacement()
                SnapshotRenderer.write(controller: self.controller, narrow: self.narrow, to: dir)
                NSApp.terminate(nil)
            }
        }
        if env["USAGE_POPOVER"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.showPopover() }
        }
    }

    // MARK: Status item

    private func currentContent() -> StatusItemContent {
        StatusItemContent.make(controller.state, narrow: narrow, now: controller.now)
    }

    private func updateItem() {
        guard let itemView else { return }
        let content = currentContent()
        itemView.narrow = narrow
        itemView.content = content
        statusItem.length = itemWidth
        // No tooltip: this runs every 30 s tick, and re-setting it kept popping the long label up
        // beside the pointer, unasked (user report 2026-12-09). The popover shows the same details.
        statusItem.button?.setAccessibilityLabel(content.accessibilityLabel)
        if let panelItemView {
            panelItemView.narrow = narrow
            panelItemView.content = content
            notch?.hostView.setLabel(content.accessibilityLabel)
        }
    }

    // MARK: Placement (left of the notch)

    private func observePlacementTriggers() {
        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.schedulePlacement() }
        }
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.activeSpaceDidChangeNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.schedulePlacement() }
            }
        }
        DistributedNotificationCenter.default().addObserver(forName: SharedPlacement.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.schedulePlacement() }
        }
    }

    /// Coalesces bursts (screen changes come in several notifications; the other app's write needs a moment).
    private func schedulePlacement() {
        placementWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.updatePlacement() }
        }
        placementWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func layoutScreens() -> [NotchLayout.Screen] {
        NSScreen.screens.map { s in
            let id = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
            return NotchLayout.Screen(frame: s.frame, visibleFrame: s.visibleFrame,
                                      leftAreaWidth: s.auxiliaryTopLeftArea?.width, safeAreaTop: s.safeAreaInsets.top,
                                      builtIn: id.map { CGDisplayIsBuiltin($0) != 0 } ?? false)
        }
    }

    /// Shows the panel left of the notch, or falls back to the status item (right mode, or no notched display).
    private func updatePlacement() {
        guard statusItem != nil, dragStartFrame == nil else { return }
        if hiddenForCompanion {
            leftActive = false
            notch?.hide()
            statusItem.isVisible = false
            if popover.isShown { popover.performClose(nil) }
            publishPlacement()
            if env["USAGE_PLACEMENT"] != nil { printPlacement() }
            return
        }
        var frame: CGRect?
        if placement == .notchLeft, let screen = NotchLayout.notchScreen(layoutScreens()) {
            var widths: [AppKind: CGFloat] = [:]
            if kind != AppKind.allCases.first {
                let ahead = SharedPlacement.leftEntries(SharedPlacement.read(), before: kind) { other, pid in
                    SharedPlacement.isRunning(pid, kind: other)
                }
                for (other, entry) in ahead {
                    widths[other] = entry.width
                    watchExit(of: entry.pid)
                }
            }
            frame = NotchLayout.panelFrame(screen: screen, width: itemWidth,
                                           slotOffset: NotchLayout.slotOffset(for: kind, leftWidths: widths))
        }
        let wasActive = leftActive
        if let frame {
            let notch = ensureNotchPanel()
            leftActive = true
            // Hide the status item completely: at length 0 macOS still keeps ~16 pt for it and shows a
            // clipped slice of the mark there (seen 2026-12-06 as a ghost left of the Codex item).
            statusItem.isVisible = false
            notch.show(frame: frame, appearance: menuBarAppearance)
        } else {
            leftActive = false
            notch?.hide()
            statusItem.length = itemWidth
            statusItem.isVisible = true
        }
        if wasActive != leftActive, popover.isShown { popover.performClose(nil) }
        publishPlacement()
        if env["USAGE_PLACEMENT"] != nil { printPlacement() }
    }

    /// NSWorkspace does not report launches/exits of menu bar-only (LSUIElement) apps, and a crash skips
    /// `applicationWillTerminate`, so watch the other app's process directly and re-place when it exits.
    private func watchExit(of pid: Int32) {
        guard peerWatches[pid] == nil else { return }
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.peerWatches.removeValue(forKey: pid)?.cancel()
                self?.schedulePlacement()
            }
        }
        source.resume()
        peerWatches[pid] = source
    }

    private func ensureNotchPanel() -> NotchPanel {
        if let notch { return notch }
        let content = currentContent()
        let view = StatusItemView(kind: kind, content: content, narrow: narrow)
        let notch = NotchPanel(itemView: view,
                               onLeftClick: { [weak self] in self?.togglePopover() },
                               onRightClick: { [weak self] in self?.showMenuFromItem() })
        notch.hostView.onDragMove = { [weak self] dx in self?.dragPanel(by: dx) }
        notch.hostView.onDragEnd = { [weak self] in self?.endPanelDrag() }
        notch.hostView.setLabel(content.accessibilityLabel)
        panelItemView = view
        self.notch = notch
        return notch
    }

    private func dragPanel(by dx: CGFloat) {
        guard let notch, leftActive, let screen = NotchLayout.notchScreen(layoutScreens()) else { return }
        if popover.isShown { popover.performClose(nil) }
        let start = dragStartFrame ?? notch.panel.frame
        dragStartFrame = start
        let x = NotchLayout.dragOriginX(start: start.minX, delta: dx, width: start.width, screen: screen)
        notch.panel.alphaValue = 0.7
        notch.panel.setFrameOrigin(NSPoint(x: x, y: start.minY))
    }

    /// Dropped past the notch: switch to the right side (saved, like choosing it in the menu).
    /// Dropped anywhere else: snap back to the slot.
    private func endPanelDrag() {
        guard let notch, dragStartFrame != nil else { return }
        dragStartFrame = nil
        notch.panel.alphaValue = 1
        let target = NotchLayout.notchScreen(layoutScreens())
            .map { NotchLayout.dropPlacement(panelMidX: notch.panel.frame.midX, screen: $0) } ?? .notchLeft
        if target == .right { setPlacement(.right) } else { updatePlacement() }
    }

    // MARK: Companion app ("앱 켤 때만 표시")

    private func observeCompanion() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let id = app?.bundleIdentifier
                MainActor.assumeIsolated {
                    guard let self, let id, self.companionIDs.contains(id) else { return }
                    self.forcedShown = false
                    self.applyCompanionVisibility()
                }
            }
        }
    }

    /// Show or hide everything for the companion rule, and pause or resume polling with it.
    private func applyCompanionVisibility() {
        let hidden = hiddenForCompanion
        controller.setPaused(hidden)
        updatePlacement()
        setCard(visible: cardEnabled && !hidden)
    }

    /// Opening the app again (Finder, Spotlight) while it runs hidden shows it until the companion changes.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if hiddenForCompanion {
            forcedShown = true
            applyCompanionVisibility()
        }
        return false
    }

    /// Appearance for the panel. The status item is hidden in left mode, so its button no longer tracks the
    /// menu bar; use the system light/dark setting as the vibrant menu bar appearance instead.
    private var menuBarAppearance: NSAppearance {
        if !leftActive, statusItem.isVisible, let button = statusItem.button { return button.effectiveAppearance }
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return NSAppearance(named: dark ? .vibrantDark : .vibrantLight) ?? NSApp.effectiveAppearance
    }

    private func syncPanelAppearance() {
        guard let notch, leftActive else { return }
        notch.panel.appearance = menuBarAppearance
    }

    private func publishPlacement(leaving: Bool = false) {
        let entry = SharedPlacement.Entry(leftActive: leftActive && !leaving, width: itemWidth, pid: getpid())
        guard entry != lastPublished else { return }
        // Another running instance of this app owns the slot: leave its entry alone.
        guard SharedPlacement.mayPublish(SharedPlacement.read(), for: kind, pid: getpid(),
                                         isRunning: { SharedPlacement.isRunning($1, kind: $0) }) else { return }
        lastPublished = entry
        SharedPlacement.publish(entry, for: kind)
    }

    private func printPlacement() {
        var line = "placement: \(placement.rawValue) leftActive=\(leftActive) hidden=\(hiddenForCompanion) paused=\(controller.paused) statusItemVisible=\(statusItem.isVisible)"
        if let screen = NotchLayout.notchScreen(layoutScreens()) {
            line += " notchX=\(screen.frame.minX + (screen.leftAreaWidth ?? 0)) menuBarHeight=\(NotchLayout.menuBarHeight(screen))"
        }
        print(line)
        if leftActive, let p = notch?.panel {
            print("notch panel: \(p.frame) visible=\(p.isVisible) onScreen=\(p.occlusionState.contains(.visible)) level=\(p.level.rawValue) window=\(p.windowNumber) appearance=\(p.effectiveAppearance.name.rawValue)")
        }
        fflush(stdout)
    }

    func applicationWillTerminate(_ notification: Notification) {
        publishPlacement(leaving: true)
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showMenuFromItem()
        } else {
            togglePopover()
        }
    }

    private func togglePopover() {
        if popover.isShown { popover.performClose(nil) } else { showPopover() }
    }

    private func showPopover() {
        NSApp.activate(ignoringOtherApps: true)
        if leftActive, let host = notch?.hostView {
            popover.show(relativeTo: host.bounds, of: host, preferredEdge: .minY)
            host.highlighted = true
        } else if let button = statusItem.button {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            button.highlight(true)
        } else {
            return
        }
        popover.contentViewController?.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) {
        statusItem.button?.highlight(false)
        notch?.hostView.highlighted = false
        // The change notice is shown once: gone after the popover that showed it closes.
        controller.dismissNotice()
    }

    // MARK: Menu

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let name = kind.displayName

        menu.addItem(item("사용량 상세 보기", #selector(menuShowDetails)))
        let refresh = item("새로고침", #selector(menuRefresh), key: "r")
        if case .rateLimited(let until) = controller.state.status, until > Date() { refresh.isEnabled = false }
        menu.addItem(refresh)
        menu.addItem(.separator())

        let widthItem = NSMenuItem(title: "메뉴 막대 폭", action: nil, keyEquivalent: "")
        let widthMenu = NSMenu()
        let def = item("기본", #selector(menuWidthDefault)); def.state = narrow ? .off : .on
        let nar = item("좁게", #selector(menuWidthNarrow)); nar.state = narrow ? .on : .off
        widthMenu.addItem(def); widthMenu.addItem(nar)
        widthItem.submenu = widthMenu
        menu.addItem(widthItem)

        let placeItem = NSMenuItem(title: "위치", action: nil, keyEquivalent: "")
        let placeMenu = NSMenu()
        placeMenu.autoenablesItems = false
        let right = item("오른쪽 (기본)", #selector(menuPlacementRight)); right.state = placement == .right ? .on : .off
        let left = item("노치 왼쪽", #selector(menuPlacementLeft)); left.state = placement == .notchLeft ? .on : .off
        placeMenu.addItem(right); placeMenu.addItem(left)
        if leftActive {
            let hint = NSMenuItem(title: "⌘ 드래그로 노치 너머에 놓으면 오른쪽으로", action: nil, keyEquivalent: "")
            hint.isEnabled = false
            placeMenu.addItem(.separator()); placeMenu.addItem(hint)
        }
        if placement == .notchLeft, !leftActive {
            let note = NSMenuItem(title: "노치가 있는 화면이 없어 오른쪽에 표시 중", action: nil, keyEquivalent: "")
            note.isEnabled = false
            placeMenu.addItem(.separator()); placeMenu.addItem(note)
        }
        placeItem.submenu = placeMenu
        menu.addItem(placeItem)

        let cardItem = item("바탕화면 카드 표시", #selector(menuToggleCard))
        cardItem.state = cardEnabled ? .on : .off
        menu.addItem(cardItem)
        let login = item("로그인 시 열기", #selector(menuToggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        let companionName: String
        switch kind {
        case .claude: companionName = "Claude"
        case .codex: companionName = "ChatGPT(Codex)"
        case .agy: companionName = "Antigravity"
        }
        let companion = item("\(companionName) 앱 켤 때만 표시", #selector(menuToggleCompanion))
        companion.state = companionOnly ? .on : .off
        menu.addItem(companion)
        let autoUpdate = item("자동 업데이트", #selector(menuToggleAutoUpdate))
        autoUpdate.state = AutoUpdater.settingOn ? .on : .off
        menu.addItem(autoUpdate)
        let version = NSMenuItem(title: "버전 \(AutoUpdater.currentVersion ?? "개발 빌드")", action: nil, keyEquivalent: "")
        version.isEnabled = false
        menu.addItem(version)
        menu.addItem(.separator())
        menu.addItem(item("\(name) 사용량 종료", #selector(NSApplication.terminate(_:)), key: "q", target: NSApp))
        return menu
    }

    private func item(_ title: String, _ action: Selector, key: String = "", target: AnyObject? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = target ?? self
        return i
    }

    private func showMenuFromItem() {
        if popover.isShown { popover.performClose(nil) }
        if leftActive, let host = notch?.hostView {
            // Opens under the panel like a status item menu; popUp blocks until the menu closes.
            host.highlighted = true
            makeMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: host)
            host.highlighted = false
            return
        }
        // Standard trick: attach the menu just for this click so it opens under the item with highlight.
        statusItem.menu = makeMenu()
        statusItem.menu?.delegate = self
        statusItem.button?.performClick(nil)
    }

    func menuDidClose(_ menu: NSMenu) {
        if statusItem.menu === menu { statusItem.menu = nil }
    }

    private func showMenuAtMouse() {
        makeMenu().popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private func installMainMenu() {
        // Accessory apps have no visible main menu, but its key equivalents (⌘R, ⌘Q) still work while active.
        let main = NSMenu()
        let appItem = NSMenuItem()
        let sub = NSMenu()
        sub.addItem(item("새로고침", #selector(menuRefresh), key: "r"))
        sub.addItem(item("종료", #selector(NSApplication.terminate(_:)), key: "q", target: NSApp))
        appItem.submenu = sub
        main.addItem(appItem)
        NSApp.mainMenu = main
    }

    @objc private func menuShowDetails() { DispatchQueue.main.async { self.showPopover() } }
    @objc private func menuRefresh() { controller.refresh(manual: true) }

    @objc private func menuWidthDefault() { setWidth(narrow: false) }
    @objc private func menuWidthNarrow() { setWidth(narrow: true) }
    private func setWidth(narrow: Bool) {
        narrowOverride = nil
        UserDefaults.standard.set(narrow ? "narrow" : "default", forKey: Settings.widthKey)
        updateItem()
        updatePlacement()
    }

    @objc private func menuPlacementRight() { setPlacement(.right) }
    @objc private func menuPlacementLeft() { setPlacement(.notchLeft) }
    private func setPlacement(_ p: Placement) {
        placementOverride = nil
        UserDefaults.standard.set(p.rawValue, forKey: Settings.placementKey)
        updatePlacement()
        updateItem()
    }

    @objc private func menuToggleCard() {
        let next = !cardEnabled
        cardOverride = nil
        UserDefaults.standard.set(next, forKey: Settings.cardKey)
        setCard(visible: next)
    }

    private func setCard(visible: Bool) {
        if visible {
            if card == nil { card = DesktopCard(controller: controller) }
            card?.show()
        } else {
            card?.hide()
        }
    }

    /// Turning it on also turns on "로그인 시 열기": the widget must already be running to see the app launch.
    @objc private func menuToggleCompanion() {
        let next = !companionOnly
        companionOverride = nil
        UserDefaults.standard.set(next, forKey: Settings.companionKey)
        forcedShown = false
        if next, SMAppService.mainApp.status != .enabled { setLogin(true) }
        applyCompanionVisibility()
    }

    /// Saved per app; turning it on checks for a release in ~3 s.
    @objc private func menuToggleAutoUpdate() {
        let next = !AutoUpdater.settingOn
        if let updater { updater.setEnabled(next) } else { UserDefaults.standard.set(next, forKey: UpdateLogic.settingKey) }
    }

    /// Turning login off also turns "앱 켤 때만 표시" off: without starting at login it cannot work.
    @objc private func menuToggleLogin() {
        let on = SMAppService.mainApp.status != .enabled
        if !on, companionOnly {
            UserDefaults.standard.set(false, forKey: Settings.companionKey)
            companionOverride = nil
            applyCompanionVisibility()
        }
        setLogin(on)
    }

    private func setLogin(_ on: Bool) {
        let service = SMAppService.mainApp
        do {
            if on { try service.register() } else { try service.unregister() }
        } catch {
            // Fails when not running from an .app bundle (e.g. `swift run`).
            let alert = NSAlert()
            alert.messageText = "로그인 시 열기를 바꾸지 못했습니다."
            alert.informativeText = "앱을 /Applications에 설치한 뒤 다시 시도하세요."
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    /// `로그인 필요` button: open where the user signs in.
    private func openSourceApp() {
        // Claude Code and agy are CLIs: Terminal is where `claude` → /login or `agy` sign-in happens.
        let ordered = kind == .codex
            ? ["/Applications/Codex.app", "/Applications/ChatGPT.app", "/System/Applications/Utilities/Terminal.app"]
            : ["/System/Applications/Utilities/Terminal.app"]
        guard let path = ordered.first(where: { FileManager.default.fileExists(atPath: $0) }) else { return }
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: .init())
        popover.performClose(nil)
    }
}

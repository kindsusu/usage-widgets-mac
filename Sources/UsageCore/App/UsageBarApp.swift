import AppKit
import SwiftUI
import Combine
import ServiceManagement

/// Entry point shared by both apps.
///
/// Environment overrides (for screenshots and checks):
/// - `USAGE_FIXTURE`: canned data instead of `source`, see `FixtureSource`.
/// - `USAGE_WIDTH=narrow|default`: menu bar width for this run (not saved).
/// - `USAGE_POPOVER=1`: open the popover right after launch.
/// - `USAGE_CARD=1`: show the desktop card for this run (not saved).
/// - `USAGE_SNAPSHOT=<dir>`: write item/popover PNGs (light + dark) to `<dir>` after 1.5 s, then quit.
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

    init(controller: UsageController, env: [String: String]) {
        self.controller = controller
        self.env = env
        if let w = env["USAGE_WIDTH"] { narrowOverride = (w == "narrow") }
        if env["USAGE_CARD"] == "1" { cardOverride = true }
    }

    private var narrow: Bool {
        narrowOverride ?? (UserDefaults.standard.string(forKey: Settings.widthKey) == "narrow")
    }
    private var cardEnabled: Bool { cardOverride ?? UserDefaults.standard.bool(forKey: Settings.cardKey) }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()

        statusItem = NSStatusBar.system.statusItem(withLength: narrow ? StatusItemView.narrowWidth : StatusItemView.defaultWidth)
        let button = statusItem.button!
        itemView = StatusItemView(kind: kind, content: currentContent(), narrow: narrow)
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
            MainActor.assumeIsolated { self?.controller.refresh() }
        }

        controller.start()
        updateItem()
        if cardEnabled { setCard(visible: true) }
        if let dir = env["USAGE_SNAPSHOT"], !dir.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self else { return }
                if let w = self.statusItem.button?.window {
                    print("status item window: \(w.frame) visible=\(w.isVisible) onScreen=\(w.occlusionState.contains(.visible)) button=\(self.statusItem.button!.bounds.size) view=\(self.itemView.frame.size)")
                }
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
        statusItem.length = narrow ? StatusItemView.narrowWidth : StatusItemView.defaultWidth
        statusItem.button?.toolTip = content.accessibilityLabel
        statusItem.button?.setAccessibilityLabel(content.accessibilityLabel)
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showMenuFromItem()
        } else if popover.isShown {
            popover.performClose(nil)
        } else {
            showPopover()
        }
    }

    private func showPopover() {
        guard let button = statusItem.button else { return }
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        button.highlight(true)
    }

    func popoverDidClose(_ notification: Notification) {
        statusItem.button?.highlight(false)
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

        let cardItem = item("바탕화면 카드 표시", #selector(menuToggleCard))
        cardItem.state = cardEnabled ? .on : .off
        menu.addItem(cardItem)
        let login = item("로그인 시 열기", #selector(menuToggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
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

    @objc private func menuToggleLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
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
        // Claude Code is a CLI: Terminal is where `claude` → /login happens.
        let ordered = kind == .claude
            ? ["/System/Applications/Utilities/Terminal.app"]
            : ["/Applications/Codex.app", "/Applications/ChatGPT.app", "/System/Applications/Utilities/Terminal.app"]
        guard let path = ordered.first(where: { FileManager.default.fileExists(atPath: $0) }) else { return }
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: .init())
        popover.performClose(nil)
    }
}

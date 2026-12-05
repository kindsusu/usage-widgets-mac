import AppKit

/// The menu bar item shown left of the notch: a borderless, non-activating panel in the menu bar strip
/// holding the same `StatusItemView` drawing. Used when the status item would be hidden behind the notch.
@MainActor
final class NotchPanel {
    let panel: NSPanel
    let hostView: NotchItemView

    init(itemView: StatusItemView, onLeftClick: @escaping () -> Void, onRightClick: @escaping () -> Void) {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: StatusItemView.defaultWidth, height: 24),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isMovable = false
        // A clear window passes clicks on its fully transparent pixels through to the menu bar, so the
        // gaps between the thin "주 87%  F 87%" glyphs were dead (Claude could not be grabbed, 2026-12-06).
        // Setting this explicitly makes the whole frame take the mouse.
        panel.ignoresMouseEvents = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        // The menu bar is kCGMainMenuWindowLevel (24); status item windows sit one above it (25).
        panel.level = .statusBar
        // No .fullScreenAuxiliary: a full-screen app hides its menu bar, so the panel must not cover it.
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]

        hostView = NotchItemView(itemView: itemView)
        hostView.onLeftClick = onLeftClick
        hostView.onRightClick = onRightClick
        panel.contentView = hostView
    }

    var isShown: Bool { panel.isVisible }

    func show(frame: NSRect, appearance: NSAppearance?) {
        panel.appearance = appearance
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func hide() { panel.orderOut(nil) }
}

/// Content view of `NotchPanel`: hosts the item drawing, takes the clicks, draws the pressed highlight.
final class NotchItemView: NSView {
    let itemView: StatusItemView
    var onLeftClick: (() -> Void)?
    var onRightClick: (() -> Void)?
    /// ⌘-drag: horizontal mouse movement since the drag began, in points.
    var onDragMove: ((CGFloat) -> Void)?
    /// ⌘-drag released after moving.
    var onDragEnd: (() -> Void)?
    var highlighted = false { didSet { if highlighted != oldValue { needsDisplay = true } } }

    init(itemView: StatusItemView) {
        self.itemView = itemView
        super.init(frame: NSRect(x: 0, y: 0, width: StatusItemView.defaultWidth, height: 24))
        itemView.frame = bounds
        itemView.autoresizingMask = [.width, .height]
        addSubview(itemView)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Same text for tooltip and accessibility as the status item button.
    func setLabel(_ label: String) {
        toolTip = label
        setAccessibilityLabel(label)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) { trackDrag(); return }
        if event.modifierFlags.contains(.control) { onRightClick?() } else { onLeftClick?() }
    }

    /// ⌘-drag, as with the menu bar's own items: the panel follows the mouse until the button is released.
    /// A ⌘-click that moves less than 3 pt does nothing.
    private func trackDrag() {
        guard let window else { return }
        let startX = NSEvent.mouseLocation.x
        var moved = false
        while let event = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let dx = NSEvent.mouseLocation.x - startX
            if event.type == .leftMouseUp {
                if moved { onDragEnd?() }
                return
            }
            if abs(dx) >= 3 { moved = true }
            if moved { onDragMove?(dx) }
        }
    }
    override func rightMouseDown(with event: NSEvent) { onRightClick?() }
    override func accessibilityPerformPress() -> Bool { onLeftClick?(); return true }
    override func accessibilityPerformShowMenu() -> Bool { onRightClick?(); return true }

    override func draw(_ dirtyRect: NSRect) {
        // Near-invisible fill over the whole item, so no pixel is fully transparent to hit-testing.
        NSColor.black.withAlphaComponent(0.004).setFill()
        bounds.fill()
        guard highlighted else { return }
        // Like the menu bar's own pressed state: a soft rounded fill behind the item.
        let palette = Palette(appearance: effectiveAppearance)
        let h = min(bounds.height, 24)
        let rect = NSRect(x: 0, y: ((bounds.height - h) / 2).rounded(), width: bounds.width, height: h)
        palette.itemText.withAlphaComponent(0.16).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
    }
}

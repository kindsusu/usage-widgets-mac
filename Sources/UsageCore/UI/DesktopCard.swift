import AppKit
import SwiftUI

/// Floating, non-activating card at desktop level with the popover content. Draggable; position remembered.
@MainActor
final class DesktopCard {
    private let panel: NSPanel

    init(controller: UsageController) {
        let host = NSHostingController(rootView: UsagePanelView(controller: controller, isCard: true)
            .background(CardBackground()))
        host.sizingOptions = [.preferredContentSize]
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: host.view.fittingSize),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentViewController = host
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        let name = "UsageCard-\(controller.state.kind.rawValue)"
        if !panel.setFrameUsingName(name), let screen = NSScreen.main {
            let v = screen.visibleFrame
            panel.setFrameTopLeftPoint(NSPoint(x: v.maxX - panel.frame.width - 24, y: v.maxY - 24))
        }
        panel.setFrameAutosaveName(name)
    }

    var isVisible: Bool { panel.isVisible }
    func show() { panel.orderFront(nil) }
    func hide() { panel.orderOut(nil) }
}

private struct CardBackground: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let p = Palette(dark: scheme == .dark)
        RoundedRectangle(cornerRadius: 14)
            .fill(p.paper.swiftUI.opacity(0.94))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(p.line.swiftUI))
    }
}

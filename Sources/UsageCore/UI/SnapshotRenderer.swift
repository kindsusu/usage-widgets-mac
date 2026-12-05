import AppKit
import SwiftUI

/// Writes PNGs of the menu bar item and popover content in light and dark, so states can be checked
/// without screen-recording permission. Used when `USAGE_SNAPSHOT=<dir>` is set.
@MainActor
enum SnapshotRenderer {
    static func write(controller: UsageController, narrow: Bool, to dir: String) {
        let url = URL(fileURLWithPath: dir, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let kind = controller.state.kind.rawValue
        let content = StatusItemContent.make(controller.state, narrow: narrow, now: controller.now)
        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!

            let width = narrow ? StatusItemView.narrowWidth : StatusItemView.defaultWidth
            let item = StatusItemView(kind: controller.state.kind, content: content, narrow: narrow)
            item.frame = NSRect(x: 0, y: 0, width: width, height: 22)
            let bar = NSView(frame: item.frame.insetBy(dx: -6, dy: -4).offsetBy(dx: 6, dy: 4))
            bar.wantsLayer = true
            bar.layer?.backgroundColor = (dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.95, alpha: 1)).cgColor
            item.frame.origin = NSPoint(x: 6, y: 4)
            bar.addSubview(item)
            save(bar, appearance: appearance, scale: 4, to: url.appendingPathComponent("\(kind)-item-\(suffix).png"))

            let panel = NSHostingView(rootView: UsagePanelView(controller: controller)
                .background(Color(nsColor: Palette(dark: dark).paper)))
            panel.frame = NSRect(origin: .zero, size: panel.fittingSize)
            save(panel, appearance: appearance, scale: 2, to: url.appendingPathComponent("\(kind)-popover-\(suffix).png"))
        }
        print("item: \(content.rows.map { "\($0.label) \($0.value)" }) cue=\(content.cue ?? "-") word=\(content.word ?? "-")")
        print("label: \(content.accessibilityLabel)")
    }

    private static func save(_ view: NSView, appearance: NSAppearance, scale: CGFloat, to file: URL) {
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = appearance
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        view.display()
        let size = view.bounds.size
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = size
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: file)
    }
}

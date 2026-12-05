import AppKit
import SwiftUI

/// Colour tokens from docs/design-mockup.html, light / dark.
public struct Palette: Sendable {
    public let dark: Bool

    public init(dark: Bool) { self.dark = dark }
    public init(appearance: NSAppearance) {
        dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    // Menu bar item
    public var itemText: NSColor { hex(dark ? 0xF3F6FB : 0x172033) }
    public var itemTrack: NSColor { hex(dark ? 0xF3F6FB : 0x172033, alpha: dark ? 0x30 : 0x26) }

    public func fill(_ level: UsageLevel) -> NSColor {
        switch level {
        case .ok: return hex(dark ? 0x47C77D : 0x18864B)
        case .warn: return hex(dark ? 0xE6A842 : 0xC27612)
        case .low: return hex(dark ? 0xFF716C : 0xC53532)
        }
    }

    // Popover / card
    public var text: NSColor { hex(dark ? 0xF3F6FB : 0x172033) }
    public var muted: NSColor { hex(dark ? 0xAEB8C7 : 0x5E6B7D) }
    public var track: NSColor { hex(dark ? 0x3A4558 : 0xDFE6EF) }
    public var line: NSColor { hex(dark ? 0x364150 : 0xDCE1E7) }
    public var soft: NSColor { hex(dark ? 0x29372E : 0xEDF2EF) }
    public var paper: NSColor { hex(dark ? 0x1D2531 : 0xFFFFFF) }

    private func hex(_ rgb: UInt32, alpha: UInt32 = 0xFF) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255, alpha: CGFloat(alpha) / 255)
    }
}

extension NSColor {
    var swiftUI: Color { Color(nsColor: self) }
}

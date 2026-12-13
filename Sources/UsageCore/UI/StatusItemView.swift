import AppKit

/// Draws the menu bar item: mark + up to two rows, 98×22 pt (56×22 narrow).
/// Sits inside the status bar button and lets clicks fall through to it.
final class StatusItemView: NSView {
    static let defaultWidth: CGFloat = 98
    static let narrowWidth: CGFloat = 56

    let kind: AppKind
    var content: StatusItemContent { didSet { if content != oldValue { needsDisplay = true } } }
    var narrow: Bool { didSet { if narrow != oldValue { needsDisplay = true } } }

    init(kind: AppKind, content: StatusItemContent, narrow: Bool) {
        self.kind = kind; self.content = content; self.narrow = narrow
        super.init(frame: NSRect(x: 0, y: 0, width: Self.defaultWidth, height: 22))
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    /// Called when the menu bar's light/dark appearance changes (the left-of-notch panel copies it).
    var onAppearanceChange: (() -> Void)?
    override func viewDidChangeEffectiveAppearance() {
        needsDisplay = true
        onAppearanceChange?()
    }

    override func draw(_ dirtyRect: NSRect) {
        let palette = Palette(appearance: effectiveAppearance)
        // Content is laid out in a 22 pt band, centred in whatever height the menu bar gives us.
        let top = ((bounds.height - 22) / 2).rounded()
        let pad: CGFloat = narrow ? 2 : 3
        let gap: CGFloat = narrow ? 2 : 4

        // Mark column, 14 pt wide; mark shrinks to 12 pt when a cue sits under it.
        let markX = pad
        if let cue = content.cue {
            let image = BrandMark.image(for: kind, size: 12)
            image.draw(in: NSRect(x: markX + 1, y: top + 0.5, width: 12, height: 12),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            drawText(cue, font: .systemFont(ofSize: 8, weight: .semibold), color: palette.itemText,
                     in: NSRect(x: markX - 2, y: top + 12.5, width: 18, height: 9), align: .center)
        } else {
            let image = BrandMark.image(for: kind, size: 14)
            image.draw(in: NSRect(x: markX, y: top + 4, width: 14, height: 14),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }

        let x0 = markX + 14 + gap
        let available = bounds.width - x0 - pad

        if let word = content.word, content.rows.isEmpty {
            var size: CGFloat = 10
            while size > 7, measure(word, .systemFont(ofSize: size, weight: .medium)).width > available { size -= 0.5 }
            drawText(word, font: .systemFont(ofSize: size, weight: .medium), color: palette.itemText,
                     in: NSRect(x: x0, y: top, width: available, height: 22), align: .left)
            return
        }

        // Labels are centred in their column so "주", "F" and "5h" share one vertical axis.
        let labelFont = NSFont.systemFont(ofSize: 9, weight: .medium)
        if narrow, let row = content.rows.first {
            // Label + bar on a 9 pt line, value centred underneath at 12 pt.
            drawText(row.label, font: labelFont, color: palette.itemText,
                     in: NSRect(x: x0, y: top, width: 12, height: 9), align: .center)
            drawBar(row, palette, NSRect(x: x0 + 14, y: top + 3, width: 20, height: 3))
            drawText(row.value, font: .monospacedDigitSystemFont(ofSize: 12, weight: .semibold), color: palette.itemText,
                     in: NSRect(x: x0, y: top + 10, width: 34, height: 12), align: .center)
            return
        }

        // The value is right-aligned to the 3 pt right padding (x0 + 74 = 95 of 98), so a 9 pt `100%`
        // (about 26 pt wide) keeps a gap after the bar, which ends at x0 + 45.
        // One row (Codex prolite) uses the same 9 pt value and bar as two rows, centred in the band:
        // an 11 pt `100%` used to run over the end of the bar (2026-12-12).
        let single = content.rows.count == 1
        let rowH: CGFloat = 10
        for (i, row) in content.rows.prefix(2).enumerated() {
            let rowTop = top + (single ? 6 : CGFloat(i) * 12)
            drawText(row.label, font: labelFont, color: palette.itemText,
                     in: NSRect(x: x0, y: rowTop, width: 14, height: rowH), align: .center)
            drawBar(row, palette, NSRect(x: x0 + 17, y: rowTop + (rowH - 3) / 2, width: 28, height: 3))
            drawText(row.value, font: .monospacedDigitSystemFont(ofSize: 9, weight: .semibold),
                     color: palette.itemText, in: NSRect(x: x0 + 50, y: rowTop, width: 24, height: rowH), align: .right)
        }
    }

    private func drawBar(_ row: StatusRow, _ palette: Palette, _ rect: NSRect) {
        palette.itemTrack.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill()
        let w = rect.width * CGFloat(row.remaining) / 100
        guard w > 0 else { return }
        palette.fill(row.level).setFill()
        NSBezierPath(roundedRect: NSRect(x: rect.minX, y: rect.minY, width: max(w, 1.5), height: rect.height),
                     xRadius: 1.5, yRadius: 1.5).fill()
    }

    private func measure(_ text: String, _ font: NSFont) -> NSSize {
        (text as NSString).size(withAttributes: [.font: font])
    }

    /// Draws one line vertically centred in `rect`, without clipping.
    private func drawText(_ text: String, font: NSFont, color: NSColor, in rect: NSRect, align: NSTextAlignment) {
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let size = (text as NSString).size(withAttributes: attrs)
        let x: CGFloat
        switch align {
        case .right: x = rect.maxX - size.width
        case .center: x = rect.midX - size.width / 2
        default: x = rect.minX
        }
        (text as NSString).draw(at: NSPoint(x: x, y: rect.midY - size.height / 2), withAttributes: attrs)
    }
}

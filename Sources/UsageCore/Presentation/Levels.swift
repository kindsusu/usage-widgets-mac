import Foundation

/// Colour band of a window, by remaining share.
public enum UsageLevel: String, Sendable, Equatable {
    case ok, warn, low

    /// >50 ok, ≤50 warn, ≤20 low.
    public init(remaining: Int) {
        self = remaining <= 20 ? .low : remaining <= 50 ? .warn : .ok
    }
}

/// The popover's state word and its glyph (`여유`, `△ 주의`, `! 임박`, `× 소진`).
public struct UsageStateWord: Sendable, Equatable {
    public var word: String
    /// Empty for 여유.
    public var glyph: String

    public init(remaining: Int) {
        switch remaining {
        case ...0: (word, glyph) = ("소진", "×")
        case ...20: (word, glyph) = ("임박", "!")
        case ...50: (word, glyph) = ("주의", "△")
        default: (word, glyph) = ("여유", "")
        }
    }

    /// `△ 주의`, or `여유` with no glyph.
    public var text: String { glyph.isEmpty ? word : glyph + " " + word }
}

import AppKit

/// Coloured brand marks rendered from SVG (not template images).
public enum BrandMark {
    static let claudeSVG = """
    <svg xmlns="http://www.w3.org/2000/svg" width="17" height="17" viewBox="3.5 4 17 17" fill-rule="evenodd" shape-rendering="crispEdges">\
    <path fill="#D97757" d="M5 6h14v2h1v6h-1v2H5v-2H4V8h1zM7.5 9v3h1.5V9zM15 9v3h1.5V9zM5.5 16h1.5v3H5.5zM8 16h1.5v3H8zM14.5 16H16v3h-1.5zM17 16h1.5v3H17z"/>\
    <path fill="#1a1410" d="M7.5 9h1.5v3H7.5zM15 9h1.5v3H15z"/></svg>
    """

    /// `const CODEX=` from the mockup, with arc flags spaced out (CoreSVG rejects packed flags like `0 013.04`).
    static let codexPath = "M8.086 .457a6.105 6.105 0 0 1 3.046 -.415c1.333 .153 2.521 .72 3.564 1.7a.117 .117 0 0 0 .107 .029c1.408 -.346 2.762 -.224 4.061 .366l.063 .03 .154 .076c1.357 .703 2.33 1.77 2.918 3.198 .278 .679 .418 1.388 .421 2.126a5.655 5.655 0 0 1 -.18 1.631 .167 .167 0 0 0 .04 .155 5.982 5.982 0 0 1 1.578 2.891c.385 1.901 -.01 3.615 -1.183 5.14l-.182 .22a6.063 6.063 0 0 1 -2.934 1.851 .162 .162 0 0 0 -.108 .102c-.255 .736 -.511 1.364 -.987 1.992 -1.199 1.582 -2.962 2.462 -4.948 2.451 -1.583 -.008 -2.986 -.587 -4.21 -1.736a.145 .145 0 0 0 -.14 -.032c-.518 .167 -1.04 .191 -1.604 .185a5.924 5.924 0 0 1 -2.595 -.622 6.058 6.058 0 0 1 -2.146 -1.781c-.203 -.269 -.404 -.522 -.551 -.821a7.74 7.74 0 0 1 -.495 -1.283 6.11 6.11 0 0 1 -.017 -3.064 .166 .166 0 0 0 .008 -.074 .115 .115 0 0 0 -.037 -.064 5.958 5.958 0 0 1 -1.38 -2.202 5.196 5.196 0 0 1 -.333 -1.589 6.915 6.915 0 0 1 .188 -2.132c.45 -1.484 1.309 -2.648 2.577 -3.493 .282 -.188 .55 -.334 .802 -.438 .286 -.12 .573 -.22 .861 -.304a.129 .129 0 0 0 .087 -.087A6.016 6.016 0 0 1 5.635 2.31C6.315 1.464 7.132 .846 8.086 .457zm-.804 7.85a.848 .848 0 0 0 -1.473 .842l1.694 2.965 -1.688 2.848a.849 .849 0 0 0 1.46 .864l1.94 -3.272a.849 .849 0 0 0 .007 -.854l-1.94 -3.393zm5.446 6.24a.849 .849 0 0 0 0 1.695h4.848a.849 .849 0 0 0 0 -1.696h-4.848z"

    static let codexSVG = """
    <svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill-rule="evenodd">\
    <defs><linearGradient id="g" x1="0" y1="0" x2="1" y2="1">\
    <stop offset="0" stop-color="#B1A7FF"/><stop offset=".5" stop-color="#7A9DFF"/><stop offset="1" stop-color="#3941FF"/>\
    </linearGradient></defs><path fill="url(#g)" d="\(codexPath)"/></svg>
    """

    /// The Windows agy widget's 16×10 pixel arch, Google blue → purple, centred in a 16×16 box.
    static let agyPath = "M6 0h4v1H6zM5 1h6v1H5zM4 2h3v1H4zM9 2h3v1H9zM4 3h2v1H4zM10 3h2v1H10zM3 4h3v1H3zM10 4h3v1H10zM3 5h2v1H3zM11 5h2v1H11zM2 6h3v1H2zM11 6h3v1H11zM2 7h2v1H2zM12 7h2v1H12zM1 8h3v1H1zM12 8h3v1H12zM1 9h2v1H1zM13 9h2v1H13z"

    static let agySVG = """
    <svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 -3 16 16" shape-rendering="crispEdges">\
    <defs><linearGradient id="a" x1="0" y1="0" x2="1" y2="0">\
    <stop offset="0" stop-color="#4285F4"/><stop offset="1" stop-color="#A142F4"/>\
    </linearGradient></defs><path fill="url(#a)" d="\(agyPath)"/></svg>
    """

    nonisolated(unsafe) private static var cache: [String: NSImage] = [:]

    /// The mark at `size` × `size` points. Main thread only.
    public static func image(for kind: AppKind, size: CGFloat) -> NSImage {
        let key = "\(kind.rawValue)-\(size)"
        if let hit = cache[key] { return hit }
        let svg: String
        switch kind {
        case .claude: svg = claudeSVG
        case .codex: svg = codexSVG
        case .agy: svg = agySVG
        }
        let image = NSImage(data: Data(svg.utf8)) ?? NSImage(size: NSSize(width: size, height: size))
        image.size = NSSize(width: size, height: size)
        cache[key] = image
        return image
    }
}

// 사용법: swift make-icon.swift <claude|codex|agy> <출력.iconset 폴더>
import AppKit

let codexPath = "M8.086.457a6.105 6.105 0 013.046-.415c1.333.153 2.521.72 3.564 1.7a.117.117 0 00.107.029c1.408-.346 2.762-.224 4.061.366l.063.03.154.076c1.357.703 2.33 1.77 2.918 3.198.278.679.418 1.388.421 2.126a5.655 5.655 0 01-.18 1.631.167.167 0 00.04.155 5.982 5.982 0 011.578 2.891c.385 1.901-.01 3.615-1.183 5.14l-.182.22a6.063 6.063 0 01-2.934 1.851.162.162 0 00-.108.102c-.255.736-.511 1.364-.987 1.992-1.199 1.582-2.962 2.462-4.948 2.451-1.583-.008-2.986-.587-4.21-1.736a.145.145 0 00-.14-.032c-.518.167-1.04.191-1.604.185a5.924 5.924 0 01-2.595-.622 6.058 6.058 0 01-2.146-1.781c-.203-.269-.404-.522-.551-.821a7.74 7.74 0 01-.495-1.283 6.11 6.11 0 01-.017-3.064.166.166 0 00.008-.074.115.115 0 00-.037-.064 5.958 5.958 0 01-1.38-2.202 5.196 5.196 0 01-.333-1.589 6.915 6.915 0 01.188-2.132c.45-1.484 1.309-2.648 2.577-3.493.282-.188.55-.334.802-.438.286-.12.573-.22.861-.304a.129.129 0 00.087-.087A6.016 6.016 0 015.635 2.31C6.315 1.464 7.132.846 8.086.457zm-.804 7.85a.848.848 0 00-1.473.842l1.694 2.965-1.688 2.848a.849.849 0 001.46.864l1.94-3.272a.849.849 0 00.007-.854l-1.94-3.393zm5.446 6.24a.849.849 0 000 1.695h4.848a.849.849 0 000-1.696h-4.848z"
let critter = "M5 6h14v2h1v6h-1v2H5v-2H4V8h1zM7.5 9v3h1.5V9zM15 9v3h1.5V9zM5.5 16h1.5v3H5.5zM8 16h1.5v3H8zM14.5 16H16v3h-1.5zM17 16h1.5v3H17z"
let eyes = "M7.5 9h1.5v3H7.5zM15 9h1.5v3H15z"

func svg(_ kind: String) -> String {
    let tile = "<rect x=\"100\" y=\"100\" width=\"824\" height=\"824\" rx=\"185\" fill=\"#F6F2EA\"/>"
    let glyph: String
    if kind == "claude" {
        glyph = "<svg x=\"272\" y=\"272\" width=\"480\" height=\"480\" viewBox=\"3.5 4 17 17\"><path d=\"\(critter)\" fill=\"#D97757\"/><path d=\"\(eyes)\" fill=\"#1a1410\"/></svg>"
    } else if kind == "agy" {
        glyph = "<defs><linearGradient id=\"a\" x1=\"0\" y1=\"0\" x2=\"1\" y2=\"0\"><stop stop-color=\"#4285F4\"/><stop offset=\"1\" stop-color=\"#A142F4\"/></linearGradient></defs><svg x=\"272\" y=\"272\" width=\"480\" height=\"480\" viewBox=\"0 -3 16 16\" shape-rendering=\"crispEdges\"><path fill=\"url(#a)\" d=\"M6 0h4v1H6zM5 1h6v1H5zM4 2h3v1H4zM9 2h3v1H9zM4 3h2v1H4zM10 3h2v1H10zM3 4h3v1H3zM10 4h3v1H10zM3 5h2v1H3zM11 5h2v1H11zM2 6h3v1H2zM11 6h3v1H11zM2 7h2v1H2zM12 7h2v1H12zM1 8h3v1H1zM12 8h3v1H12zM1 9h2v1H1zM13 9h2v1H13z\"/></svg>"
    } else {
        glyph = "<defs><linearGradient id=\"g\" x1=\"0\" y1=\"0\" x2=\"1\" y2=\"1\"><stop stop-color=\"#B1A7FF\"/><stop offset=\".5\" stop-color=\"#7A9DFF\"/><stop offset=\"1\" stop-color=\"#3941FF\"/></linearGradient></defs><svg x=\"272\" y=\"272\" width=\"480\" height=\"480\" viewBox=\"0 0 24 24\"><path fill-rule=\"evenodd\" fill=\"url(#g)\" d=\"\(codexPath)\"/></svg>"
    }
    return "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1024\" height=\"1024\" viewBox=\"0 0 1024 1024\">\(tile)\(glyph)</svg>"
}

let args = CommandLine.arguments
guard args.count == 3, let image = NSImage(data: Data(svg(args[1]).utf8)) else { FileHandle.standardError.write(Data("SVG 렌더 실패\n".utf8)); exit(1) }
let dir = args[2]
try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = base * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: px, height: px))
        NSGraphicsContext.restoreGraphicsState()
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(dir)/\(name)"))
    }
}

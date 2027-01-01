// Run from the repository root with swift scripts/generate_brand.swift.
import AppKit

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let catalog = root.appendingPathComponent("Sources/PortPilot/Assets.xcassets")
let brand = root.appendingPathComponent("assets/brand")
let menu = catalog.appendingPathComponent("MenuBarIcon.imageset")
let icons = catalog.appendingPathComponent("AppIcon.appiconset")

func svg(_ body: String, size: Int = 100, height: Int? = nil) -> String {
    let h = height ?? size
    return """
    <svg xmlns="http://www.w3.org/2000/svg" width="\(size)" height="\(h)" viewBox="0 0 \(size) \(h)">
      \(body)
    </svg>

    """
}

// At menu-bar sizes the four ports, hexagonal hub and firewall merge.
// Keep Padma's five petals and cut three connected terminals into the silhouette.
let lotus = """
M50 2 Q66 19 67 34 Q76 26 92 22 Q91 42 82 54 Q90 52 99 55
Q86 82 66 84 Q53 85 50 98 Q47 85 34 84 Q14 82 1 55 Q10 52 18 54
Q9 42 8 22 Q24 26 33 34 Q34 19 50 2 Z
"""
let network = """
M46.5 81 V69 L29 56 A7.5 7.5 0 1 1 35 51 L46.5 60 V39
A7.5 7.5 0 1 1 53.5 39 V60 L65 51 A7.5 7.5 0 1 1 71 56
L53.5 69 V81 Z
"""
let template = svg("""
<path fill="black" fill-rule="evenodd" d="\(lotus) \(network)"/>
""")
let inks = """
<defs>
  <linearGradient id="petals" x1="0%" y1="0%" x2="0%" y2="100%">
    <stop stop-color="#65dcff"/><stop offset="0.5" stop-color="#1561ef"/><stop offset="1" stop-color="#a469ff"/>
  </linearGradient>
</defs>
"""
let compactMark = """
<path d="\(lotus)" fill="url(#petals)"/>
<path d="\(network)" fill="#b3ffde"/>
"""
let banner = svg("""
<title>PortPilot</title>
\(inks)
<rect width="440" height="128" rx="24" fill="#02021c"/>
<g transform="translate(24 18) scale(0.92)">\(compactMark)</g>
<text x="137" y="85" fill="#f3f6f9" font-family="-apple-system,BlinkMacSystemFont,Helvetica,Arial,sans-serif"
  font-size="61" font-weight="650" letter-spacing="-2">PortPilot</text>
""", size: 440, height: 128)

guard let padma = NSImage(contentsOf: brand.appendingPathComponent("portpilot-padma.png")),
      let compact = NSImage(data: Data(svg("\(inks)\n\(compactMark)").utf8)),
      let glyph = NSImage(data: Data(template.utf8)) else { fatalError("Cannot load Padma artwork") }

func png(size: Int, draw: (CGRect) -> Void) -> Data {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
              bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
              colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: bitmap) else { fatalError("Cannot render icon") }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    draw(CGRect(x: 0, y: 0, width: size, height: size))
    NSGraphicsContext.restoreGraphicsState()
    guard let data = bitmap.representation(using: .png, properties: [:]) else { fatalError("Cannot encode PNG") }
    return data
}

func appIcon(pixels: Int) -> Data {
    png(size: pixels) { bounds in
        let inset = (bounds.width * 0.08).rounded()
        let tile = bounds.insetBy(dx: inset, dy: inset)
        let radius = tile.width * 0.23
        let bezel = NSBezierPath(roundedRect: tile, xRadius: radius, yRadius: radius)
        if pixels <= 32 {
            NSColor(srgbRed: 0.008, green: 0.008, blue: 0.11, alpha: 1).setFill()
            bezel.fill()
            compact.draw(in: tile.insetBy(dx: inset, dy: inset))
        } else {
            bezel.addClip()
            padma.draw(in: tile)
        }
    }
}

let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: icons.appendingPathComponent("Contents.json"))) as! [String: Any]
let images = manifest["images"] as! [[String: String]]
for entry in images {
    guard let name = entry["filename"], let size = entry["size"], let scale = entry["scale"],
          let points = Int(size.prefix { $0 != "x" }), let factor = Int(scale.dropLast())
    else { fatalError("Invalid app icon entry: \(entry)") }
    try appIcon(pixels: points * factor).write(to: icons.appendingPathComponent(name), options: .atomic)
}
try template.write(to: menu.appendingPathComponent("portpilot-network.svg"), atomically: true, encoding: .utf8)
try png(size: 40) { glyph.draw(in: $0) }.write(to: root.appendingPathComponent("Sources/PortPilot/menubar_icon.png"), options: .atomic)
try appIcon(pixels: 512).write(to: brand.appendingPathComponent("portpilot-app-icon.png"), options: .atomic)
try svg("\(inks)\n\(compactMark)").write(to: brand.appendingPathComponent("portpilot-network.svg"), atomically: true, encoding: .utf8)
try banner.write(to: brand.appendingPathComponent("portpilot-wordmark.svg"), atomically: true, encoding: .utf8)
print("Generated \(images.count) app icons, menu template and brand previews.")

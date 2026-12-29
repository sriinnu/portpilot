// Run from the repository root with swift scripts/generate_brand.swift.
// One vector drawing supplies the app, menu template, and README.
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

let inks = """
<defs>
  <linearGradient id="copper" x1="20%" y1="0%" x2="75%" y2="100%">
    <stop stop-color="#ffe1ad"/><stop offset="0.5" stop-color="#ffab70"/><stop offset="1" stop-color="#ed7647"/>
  </linearGradient>
  <linearGradient id="tile" x1="25%" y1="0%" x2="70%" y2="100%">
    <stop stop-color="#263d49"/><stop offset="0.52" stop-color="#14232f"/><stop offset="1" stop-color="#09121f"/>
  </linearGradient>
</defs>
"""

// Three input ports converge on a single path through a staggered brick wall.
// Omit the bricks at menu-bar sizes so the gaps around the path stay open.
func mark(template: Bool = false, compact: Bool = false) -> String {
    let rim = template ? "black" : "url(#copper)"
    let trace = template ? "black" : "#62ebdc"
    let ports = template ? "black" : "#a2fff0"
    let shield = "M50 5 C61 11 76 16 89 18 V43 C89 66 73 84 50 95 C27 84 11 66 11 43 V18 C24 16 39 11 50 5 Z"
    let circuit = compact ? "M28 34 L50 54 L72 34 M50 32 V71" : "M29 32 V38 L50 51 L71 38 V32 M50 29 V72"
    let wall = compact ? "" : """
    <g fill="#ffab70">
      <path d="M17 46 H31 V53 H18 Z M19 56 H26 V63 H22 Z M29 56 H42 V63 H29 Z M25 66 H40 V73 H31 Z"/>
      <path d="M83 46 H69 V53 H82 Z M81 56 H74 V63 H78 Z M71 56 H58 V63 H71 Z M75 66 H60 V73 H69 Z"/>
    </g>
    """
    let nodes = compact ? [(28, 34), (50, 30), (72, 34), (50, 71)] : [(29, 32), (50, 29), (71, 32), (50, 72)]
    let circles = nodes.map { x, y in
        "<circle cx=\"\(x)\" cy=\"\(y)\" r=\"\(compact ? 8 : 6)\"/>"
    }.joined()
    return """
    <path d="\(shield)" fill="none" stroke="\(rim)" stroke-linejoin="round" stroke-width="\(compact ? 9 : 6.5)"/>
    \(wall)
    <path d="\(circuit)" fill="none" stroke="\(trace)" stroke-linejoin="round" stroke-width="\(compact ? 6.5 : 5)"/>
    <g fill="\(ports)">\(circles)</g>
    """
}

func tile(compact: Bool) -> String {
    svg("""
    \(inks)
    <rect x="8" y="8" width="84" height="84" rx="19" fill="url(#tile)" stroke="#48606a" stroke-width="0.4"/>
    <g transform="translate(16 16) scale(0.68)">\(mark(compact: compact))</g>
    """)
}

func png(_ vector: String, size: Int) throws -> Data {
    guard let image = NSImage(data: Data(vector.utf8)),
          let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
              bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
              colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: bitmap) else { fatalError("Cannot render vector") }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    image.draw(in: CGRect(x: 0, y: 0, width: size, height: size))
    NSGraphicsContext.restoreGraphicsState()
    guard let data = bitmap.representation(using: .png, properties: [:]) else { fatalError("Cannot encode PNG") }
    return data
}

let banner = svg("""
<title>PortPilot</title>
\(inks)
<rect width="440" height="128" rx="24" fill="url(#tile)"/>
<g transform="translate(24 18) scale(0.92)">\(mark())</g>
<text x="137" y="85" fill="#f3f6f9" font-family="-apple-system,BlinkMacSystemFont,Helvetica,Arial,sans-serif"
  font-size="61" font-weight="650" letter-spacing="-2">PortPilot</text>
""", size: 440, height: 128)
let template = svg(mark(template: true, compact: true))
let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: icons.appendingPathComponent("Contents.json"))) as! [String: Any]
let images = manifest["images"] as! [[String: String]]
for entry in images {
    guard let name = entry["filename"], let size = entry["size"], let scale = entry["scale"],
          let points = Int(size.prefix { $0 != "x" }), let factor = Int(scale.dropLast())
    else { fatalError("Invalid app icon entry: \(entry)") }
    let pixels = points * factor
    try png(tile(compact: pixels <= 32), size: pixels).write(to: icons.appendingPathComponent(name), options: .atomic)
}
try template.write(to: menu.appendingPathComponent("portpilot-network.svg"), atomically: true, encoding: .utf8)
try png(template, size: 40).write(to: root.appendingPathComponent("Sources/PortPilot/menubar_icon.png"), options: .atomic)
try png(tile(compact: false), size: 512).write(to: brand.appendingPathComponent("portpilot-app-icon.png"), options: .atomic)
try svg("\(inks)\n\(mark())").write(to: brand.appendingPathComponent("portpilot-network.svg"), atomically: true, encoding: .utf8)
try banner.write(to: brand.appendingPathComponent("portpilot-wordmark.svg"), atomically: true, encoding: .utf8)
print("Generated \(images.count) app icons, menu template and brand previews.")

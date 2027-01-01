import SwiftUI

/// The dot pattern is decorative. Endpoints occupy ranked, fixed slots and
/// represent observed TCP ports, never physical locations or inferred routes.
struct ConnectionMap: View {
    struct Node: Identifiable {
        let id: Int
        let count: Int

        static func ranked(_ rows: [EstablishedConnection]) -> [Self] {
            let ports = rows.compactMap { ConnectionSearch.port($0.remoteAddress) }
            return Dictionary(grouping: ports, by: { $0 })
                .map { Self(id: $0.key, count: $0.value.count) }
                .sorted { $0.count == $1.count ? $0.id < $1.id : $0.count > $1.count }
        }
    }

    let nodes: [Node]
    var status: String? = nil
    let select: (Int) -> Void

    private static let slots: [CGPoint] = [
        .init(x: 0.79, y: 0.25), .init(x: 0.20, y: 0.32), .init(x: 0.78, y: 0.80),
        .init(x: 0.23, y: 0.81), .init(x: 0.48, y: 0.12)
    ]

    private var colors: [Color] {
        [Theme.paletteAccent, Theme.Section.cloudflare, Theme.Section.proxy, Theme.Section.local, Theme.Section.database]
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let origin = CGPoint(x: size.width * 0.5, y: size.height * 0.60)
            let count = min(nodes.count, size.width < 345 ? 3 : Self.slots.count)
            ZStack {
                Canvas { context, canvas in
                    var dots = Path()
                    for point in Self.world {
                        let x = point.x * canvas.width / 700
                        let y = point.y * canvas.height / 225
                        dots.addEllipse(in: CGRect(x: x, y: y, width: 2, height: 2))
                    }
                    context.fill(dots, with: .color(.primary.opacity(0.16)))
                    for i in 0..<count {
                        let end = location(i, canvas)
                        var curve = Path()
                        curve.move(to: origin)
                        let middle = CGPoint(x: (origin.x + end.x) / 2, y: end.y < origin.y ? end.y - 20 : end.y + 19)
                        curve.addQuadCurve(to: end, control: middle)
                        context.stroke(curve, with: .color(colors[i].opacity(0.86)), lineWidth: 1.65)
                    }
                }.accessibilityHidden(true)
                if count > 0 {
                    Label("This Mac", systemImage: "desktopcomputer")
                        .font(.caption.bold()).padding(7)
                        .background(Theme.Surface.chromeTint, in: Capsule())
                        .overlay(Capsule().strokeBorder(Theme.paletteAccent.opacity(0.75)))
                        .position(origin)
                    ForEach(0..<count, id: \.self) { i in
                        let node = nodes[i]
                        Button { select(node.id) } label: {
                            HStack(spacing: 5) {
                                Circle().fill(colors[i]).frame(width: 7, height: 7)
                                Text(":" + String(node.id)).fontWeight(.semibold)
                                Text(String(node.count)).foregroundStyle(.secondary)
                            }
                            .font(.caption.monospacedDigit()).padding(.horizontal, 8).padding(.vertical, 5)
                            .background(Theme.Surface.windowBackground, in: Capsule())
                            .overlay(Capsule().strokeBorder(colors[i].opacity(0.45)))
                        }.buttonStyle(.plain)
                        .accessibilityLabel("Remote port \(String(node.id)), \(node.count) connections")
                        .help("Show connections on remote port \(String(node.id))")
                        .position(location(i, size))
                    }
                } else {
                    Text(status ?? "No remote ports to plot").padding(8).background(Theme.Surface.windowBackground, in: Capsule())
                }
            }
            .overlay(alignment: .bottomLeading) {
                if !nodes.isEmpty, let status {
                    Text(status).font(.caption).padding(5)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private func location(_ index: Int, _ size: CGSize) -> CGPoint {
        let point = Self.slots[index]
        return CGPoint(x: point.x * size.width, y: point.y * size.height)
    }

    /// Hand-drawn outlines from the Overview concept, in a 700 × 225 grid.
    static let world: [CGPoint] = {
        let contours: [[Int]] = [
            [22, 43, 46, 32, 69, 36, 96, 24, 116, 25, 139, 18, 174, 23, 166, 32, 186, 40, 158, 45, 169, 55, 185, 50, 193, 35, 218, 48, 215, 57, 238, 59, 216, 64, 207, 73, 195, 76, 189, 87, 175, 91, 179, 103, 170, 99, 168, 91, 145, 94, 145, 104, 154, 112, 165, 109, 160, 116, 176, 122, 184, 128, 177, 131, 166, 121, 152, 119, 141, 113, 131, 110, 124, 102, 121, 95, 111, 92, 105, 85, 101, 73, 102, 67, 95, 55, 83, 48, 64, 45, 41, 55, 24, 54, 37, 47],
            [120, 13, 155, 8, 179, 17, 157, 21, 134, 17],
            [198, 21, 215, 17, 224, 27, 211, 36],
            [230, 17, 278, 7, 307, 12, 298, 24, 278, 32, 254, 51, 245, 46, 242, 31, 225, 25],
            [181, 123, 202, 119, 213, 124, 223, 125, 234, 135, 252, 138, 264, 145, 252, 165, 241, 170, 235, 180, 223, 189, 217, 206, 227, 213, 213, 212, 202, 194, 204, 177, 196, 161, 183, 155, 175, 137],
            [176, 109, 188, 110, 195, 114, 183, 113],
            [192, 115, 205, 115, 203, 117, 192, 118],
            [303, 42, 316, 39, 321, 45, 306, 47],
            [334, 64, 333, 55, 338, 51, 343, 62],
            [326, 62, 327, 57, 331, 59, 330, 64],
            [354, 52, 359, 39, 384, 23, 407, 26, 410, 34, 396, 37, 386, 51, 379, 50, 385, 38, 367, 51],
            [318, 77, 335, 72, 344, 64, 353, 61, 351, 53, 366, 54, 375, 58, 395, 45, 413, 36, 436, 40, 454, 29, 465, 30, 475, 21, 528, 17, 546, 27, 576, 20, 588, 27, 618, 28, 635, 36, 656, 32, 680, 40, 653, 44, 646, 54, 630, 67, 629, 54, 636, 43, 617, 49, 606, 56, 592, 54, 597, 70, 587, 76, 580, 91, 569, 85, 564, 95, 552, 99, 551, 112, 543, 111, 532, 120, 523, 109, 526, 124, 534, 134, 528, 136, 516, 121, 517, 114, 509, 104, 498, 100, 488, 109, 479, 123, 470, 106, 466, 93, 453, 94, 442, 88, 433, 94, 416, 87, 395, 85, 383, 80, 382, 88, 371, 84, 365, 89, 360, 88, 357, 80, 347, 75, 355, 87, 350, 88, 340, 78, 328, 79, 321, 89, 308, 90],
            [341, 87, 363, 83, 377, 90, 397, 88, 403, 101, 415, 113, 432, 110, 424, 122, 414, 128, 407, 139, 408, 152, 399, 156, 396, 167, 383, 179, 370, 180, 362, 166, 355, 149, 356, 132, 346, 123, 326, 121, 314, 108, 320, 95],
            [410, 87, 425, 84, 447, 101, 432, 109, 422, 108],
            [421, 147, 426, 143, 422, 158, 417, 164, 416, 153],
            [482, 125, 486, 129, 485, 133, 481, 132],
            [614, 66, 611, 78, 600, 90, 591, 92, 602, 83, 605, 74],
            [571, 114, 576, 111, 582, 126, 575, 120],
            [533, 132, 549, 137, 554, 150, 545, 148],
            [553, 143, 560, 131, 572, 129, 573, 142, 564, 145],
            [560, 150, 582, 154, 577, 157, 559, 154],
            [586, 145, 597, 142, 614, 147, 617, 153, 603, 151],
            [567, 165, 578, 160, 585, 154, 597, 157, 606, 153, 611, 162, 618, 157, 623, 165, 633, 173, 626, 191, 619, 196, 608, 194, 595, 185, 573, 188, 565, 178],
            [612, 199, 619, 198, 616, 204],
            [655, 183, 659, 187, 653, 197, 650, 194],
            [649, 196, 639, 208, 634, 209, 638, 201]
        ]
        var path = Path()
        for polygon in contours {
            let points = stride(from: 0, to: polygon.count, by: 2).map {
                CGPoint(x: polygon[$0], y: polygon[$0 + 1])
            }
            path.addLines(points)
            path.closeSubpath()
        }
        var dots: [CGPoint] = []
        for y in stride(from: 0, to: 225, by: 6) {
            for x in stride(from: 0, to: 700, by: 6) {
                let point = CGPoint(x: x, y: y)
                if path.contains(point) { dots.append(point) }
            }
        }
        return dots
    }()
}

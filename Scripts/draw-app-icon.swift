import CoreGraphics
import Foundation
import ImageIO

// Draw on a 1024-point canvas, then rasterize each macOS icon size independently.
private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
private typealias Stop = (location: CGFloat, hex: UInt32, alpha: CGFloat)

private func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 255) / 255,
        green: CGFloat((hex >> 8) & 255) / 255,
        blue: CGFloat(hex & 255) / 255,
        alpha: alpha
    )
}

private func gradient(_ stops: [Stop]) -> CGGradient {
    CGGradient(
        colorsSpace: colorSpace,
        colors: stops.map { color($0.hex, $0.alpha) } as CFArray,
        locations: stops.map(\.location)
    )!
}

private extension CGContext {
    func fill(_ path: CGPath, _ hex: UInt32, alpha: CGFloat = 1) {
        setFillColor(color(hex, alpha))
        addPath(path)
        fillPath()
    }

    func outline(_ path: CGPath, _ hex: UInt32, width: CGFloat, alpha: CGFloat = 1) {
        setStrokeColor(color(hex, alpha))
        setLineWidth(width)
        addPath(path)
        strokePath()
    }

    func clipped(to path: CGPath, draw: () -> Void) {
        saveGState()
        addPath(path)
        clip()
        draw()
        restoreGState()
    }

    func linear(_ stops: [Stop], from start: CGPoint, to end: CGPoint) {
        drawLinearGradient(gradient(stops), start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    func glow(_ stops: [Stop], at center: CGPoint, radius: CGFloat) {
        drawRadialGradient(gradient(stops), startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    }
}

private func polygon(_ points: [(CGFloat, CGFloat)]) -> CGPath {
    let path = CGMutablePath()
    path.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
    path.closeSubpath()
    return path
}

private func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

private func tileShape() -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 342, y: 920))
    path.addLine(to: CGPoint(x: 682, y: 920))
    path.addCurve(to: CGPoint(x: 924, y: 678), control1: CGPoint(x: 867, y: 920), control2: CGPoint(x: 924, y: 863))
    path.addLine(to: CGPoint(x: 924, y: 338))
    path.addCurve(to: CGPoint(x: 682, y: 96), control1: CGPoint(x: 924, y: 153), control2: CGPoint(x: 867, y: 96))
    path.addLine(to: CGPoint(x: 342, y: 96))
    path.addCurve(to: CGPoint(x: 100, y: 338), control1: CGPoint(x: 157, y: 96), control2: CGPoint(x: 100, y: 153))
    path.addLine(to: CGPoint(x: 100, y: 678))
    path.addCurve(to: CGPoint(x: 342, y: 920), control1: CGPoint(x: 100, y: 863), control2: CGPoint(x: 157, y: 920))
    path.closeSubpath()
    return path
}

private func drawTile(in context: CGContext) {
    let tile = tileShape()
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -19), blur: 29, color: color(0x02091B, 0.53))
    context.fill(tile, 0x122146)
    context.restoreGState()

    context.clipped(to: tile) {
        context.linear([(0, 0x18446B, 1), (0.50, 0x142853, 1), (1, 0x101A37, 1)],
                       from: CGPoint(x: 180, y: 925), to: CGPoint(x: 808, y: 90))
        context.glow([(0, 0x39BFD1, 0.72), (0.42, 0x289AB4, 0.25), (1, 0x2291A9, 0)],
                     at: CGPoint(x: 262, y: 910), radius: 666)
        context.glow([(0, 0x475BEA, 0.48), (1, 0x3B4FDB, 0)],
                     at: CGPoint(x: 899, y: 61), radius: 598)
        context.outline(tile, 0x071631, width: 10, alpha: 0.49)
        context.outline(tile, 0xD4FBFF, width: 4, alpha: 0.34)
    }
}

private func drawBackingCard(
    in context: CGContext, center: CGPoint, degrees: CGFloat, colors: [Stop], highlight: UInt32
) {
    context.saveGState()
    context.translateBy(x: center.x, y: center.y)
    context.rotate(by: degrees * .pi / 180)
    let card = rounded(CGRect(x: -308, y: -210, width: 616, height: 420), 42)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -13), blur: 23, color: color(0x020A21, 0.43))
    context.fill(card, 0x17284E)
    context.restoreGState()
    context.clipped(to: card) {
        context.linear(colors, from: CGPoint(x: -255, y: 211), to: CGPoint(x: 236, y: -211))
        context.outline(rounded(CGRect(x: -296, y: -198, width: 592, height: 396), 33),
                        0x081D46, width: 5, alpha: 0.20)
        context.outline(card, highlight, width: 6, alpha: 0.81)
    }
    context.restoreGState()
}

private func drawSky(in context: CGContext) {
    context.linear([(0, 0x303982, 1), (0.34, 0x69528D, 1), (0.71, 0xEB857B, 1), (1, 0xFECB88, 1)],
                   from: CGPoint(x: 138, y: 420), to: CGPoint(x: 360, y: 158))
    let sun = CGPoint(x: 469, y: 279)
    context.glow([(0, 0xFFFBA7, 0.85), (0.44, 0xFFB672, 0.59), (1, 0xFFA677, 0)], at: sun, radius: 176)
    let disk = CGPath(ellipseIn: CGRect(x: sun.x - 55, y: sun.y - 55, width: 110, height: 110), transform: nil)
    context.clipped(to: disk) {
        context.linear([(0, 0xFFF9C6, 1), (0.52, 0xFFDF8D, 1), (1, 0xFFAE65, 1)],
                       from: CGPoint(x: 447, y: 334), to: CGPoint(x: 476, y: 223))
    }

    // Thin bands of cloud catch the light beneath the sun.
    let cloud = CGMutablePath()
    cloud.move(to: CGPoint(x: 332, y: 215))
    cloud.addQuadCurve(to: CGPoint(x: 635, y: 235), control: CGPoint(x: 452, y: 244))
    cloud.addQuadCurve(to: CGPoint(x: 332, y: 215), control: CGPoint(x: 508, y: 222))
    context.fill(cloud, 0xFFD8B2, alpha: 0.57)
    for (x, y, width, thickness) in [(12.0, 335.0, 105.0, 2.0), (44, 319, 111, 3), (540, 314, 75, 2), (557, 260, 100, 4)] {
        context.fill(rounded(CGRect(x: x, y: y, width: width, height: thickness), thickness / 2), 0xFFE7D8, alpha: 0.30)
    }
}

private func drawMountains(in context: CGContext) {
    let far = polygon([(0, 201), (69, 237), (133, 211), (177, 235), (231, 195), (278, 201), (335, 170),
                       (377, 180), (411, 167), (459, 185), (501, 199), (538, 229), (555, 237), (585, 207),
                       (633, 237), (640, 236), (640, 117), (0, 117)])
    context.clipped(to: far) {
        context.linear([(0, 0x9E7296, 1), (1, 0x4F6F96, 1)], from: CGPoint(x: 427, y: 242), to: CGPoint(x: 409, y: 127))
    }
    let left = polygon([(0, 190), (74, 224), (116, 218), (158, 255), (191, 270), (238, 318), (283, 269),
                        (303, 251), (329, 226), (351, 222), (391, 177), (435, 145), (313, 117), (0, 117)])
    context.clipped(to: left) {
        context.linear([(0, 0x79B5C9, 1), (0.44, 0x327FA9, 1), (1, 0x275782, 1)],
                       from: CGPoint(x: 239, y: 316), to: CGPoint(x: 173, y: 112))
    }
    context.fill(polygon([(238, 318), (234, 281), (216, 257), (225, 238), (181, 207), (159, 171),
                          (106, 149), (0, 137), (0, 190), (74, 224), (116, 218), (158, 255), (191, 270)]), 0x236890, alpha: 0.83)
    context.fill(polygon([(149, 246), (191, 270), (238, 318), (283, 269), (304, 250), (280, 255),
                          (263, 249), (250, 263), (238, 274), (225, 269), (216, 254), (203, 271),
                          (178, 246), (181, 257)]), 0xDFF8F5)
    context.fill(polygon([(238, 318), (234, 281), (225, 269), (216, 254), (203, 271), (178, 246),
                          (181, 257), (149, 246), (191, 270)]), 0x81BDCC)
    context.fill(polygon([(249, 265), (266, 249), (307, 218), (282, 225), (267, 234), (258, 228),
                          (235, 206), (243, 240)]), 0x8AC2D1, alpha: 0.68)
    context.fill(polygon([(63, 209), (115, 218), (100, 205), (111, 194), (75, 177), (82, 196), (48, 191)]), 0x63ADBF, alpha: 0.56)

    let right = polygon([(640, 249), (603, 257), (562, 225), (525, 216), (484, 183), (460, 181), (422, 150),
                         (371, 130), (489, 114), (640, 122)])
    context.clipped(to: right) {
        context.linear([(0, 0x618DB3, 1), (0.55, 0x387DA3, 1), (1, 0x205477, 1)],
                       from: CGPoint(x: 545, y: 260), to: CGPoint(x: 571, y: 117))
    }
    context.fill(polygon([(603, 257), (580, 226), (559, 211), (555, 194), (517, 172), (549, 183),
                          (571, 183), (586, 199), (609, 204), (640, 212), (640, 249)]), 0x78A0BE, alpha: 0.51)
    context.fill(polygon([(603, 257), (562, 225), (525, 216), (551, 214), (578, 230), (581, 226), (609, 247),
                          (634, 244), (640, 249)]), 0xD6DADC, alpha: 0.80)
}

private func drawWater(in context: CGContext) {
    let lake = CGMutablePath()
    lake.move(to: CGPoint(x: 0, y: 107))
    lake.addCurve(to: CGPoint(x: 377, y: 139), control1: CGPoint(x: 164, y: 163), control2: CGPoint(x: 318, y: 151))
    lake.addCurve(to: CGPoint(x: 640, y: 128), control1: CGPoint(x: 480, y: 128), control2: CGPoint(x: 536, y: 143))
    lake.addLine(to: CGPoint(x: 640, y: 0))
    lake.addLine(to: .zero)
    lake.closeSubpath()
    context.clipped(to: lake) {
        context.linear([(0, 0x65BAC6, 1), (0.29, 0x2296AC, 1), (1, 0x0F426D, 1)],
                       from: CGPoint(x: 330, y: 148), to: CGPoint(x: 350, y: 0))
        context.glow([(0, 0xFFD597, 0.91), (0.45, 0xF5C997, 0.37), (1, 0xFFC17A, 0)],
                     at: CGPoint(x: 464, y: 142), radius: 119)
        for (x, y, width, thickness, alpha) in [
            (374.0, 132.0, 150.0, 3.0, 0.88), (421, 122, 85, 3, 0.80), (367, 111, 115, 4, 0.60),
            (418, 99, 114, 3, 0.58), (365, 82, 150, 4, 0.47), (410, 69, 90, 3, 0.43),
            (82, 110, 108, 3, 0.31), (201, 88, 119, 3, 0.31), (176, 55, 218, 4, 0.30),
            (282, 25, 137, 4, 0.24), (502, 52, 97, 3, 0.24)
        ] {
            context.fill(rounded(CGRect(x: x, y: y, width: width, height: thickness), thickness / 2), 0xFFEDBE, alpha: alpha)
        }
    }

    context.fill(polygon([(0, 153), (56, 149), (131, 135), (177, 131), (125, 118), (76, 110), (26, 91), (0, 85)]), 0x134D6A)
    context.fill(polygon([(640, 161), (616, 153), (588, 151), (537, 132), (575, 129), (615, 117), (640, 116)]), 0x21617D)
    context.fill(polygon([(0, 51), (45, 40), (100, 26), (171, 15), (201, 0), (0, 0)]), 0x122F4E)
    context.fill(polygon([(640, 65), (612, 54), (587, 35), (557, 28), (525, 10), (501, 0), (640, 0)]), 0x122F4E)
    for (x, y, height, shade) in [
        (22.0, 40.0, 112.0, UInt32(0x153B55)), (54, 28, 79, 0x122F4E), (91, 23, 55, 0x112F4C),
        (115, 18, 39, 0x122F4E), (617, 48, 107, 0x153B55), (590, 30, 76, 0x122F4E), (556, 19, 52, 0x112F4C)
    ] {
        let spread = height * 0.26
        context.fill(polygon([(x, y + height), (x + spread * 0.46, y + height * 0.61),
                              (x + spread * 0.22, y + height * 0.65), (x + spread * 0.74, y + height * 0.34),
                              (x + spread * 0.42, y + height * 0.39), (x + spread, y), (x - spread, y),
                              (x - spread * 0.42, y + height * 0.39), (x - spread * 0.74, y + height * 0.34),
                              (x - spread * 0.22, y + height * 0.65), (x - spread * 0.46, y + height * 0.61)]), shade)
    }
}

private func drawFrontCard(in context: CGContext) {
    let rect = CGRect(x: 178, y: 275, width: 668, height: 460)
    let card = rounded(rect, 47)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -18), blur: 28, color: color(0x040B25, 0.69))
    context.fill(card, 0x123C61)
    context.restoreGState()
    context.clipped(to: card) {
        context.linear([(0, 0xFCF9FF, 1), (0.44, 0xBFEDFA, 1), (0.74, 0x74BFD9, 1), (1, 0x478CAF, 1)],
                       from: CGPoint(x: 227, y: 726), to: CGPoint(x: 818, y: 276))
        context.outline(card, 0xEAFCFF, width: 4, alpha: 0.68)
    }
    let image = CGRect(x: 193, y: 296, width: 638, height: 424)
    context.clipped(to: rounded(image, 34)) {
        context.translateBy(x: image.minX, y: image.minY)
        context.scaleBy(x: image.width / 640, y: image.height / 420)
        drawSky(in: context)
        drawMountains(in: context)
        drawWater(in: context)
    }
    context.outline(rounded(image, 34), 0x122A63, width: 2, alpha: 0.42)
}

private struct PNGWriteError: Error {}

private func writeIcon(size: Int, to url: URL) throws {
    guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw PNGWriteError()
    }
    let scale = CGFloat(size) / 1024
    context.scaleBy(x: scale, y: scale)
    drawTile(in: context)
    drawBackingCard(in: context, center: CGPoint(x: 526, y: 534), degrees: -12,
                    colors: [(0, 0x62F1D9, 1), (0.49, 0x219DAD, 1), (1, 0x2755AA, 1)], highlight: 0x96FAEE)
    drawBackingCard(in: context, center: CGPoint(x: 490, y: 514), degrees: 11,
                    colors: [(0, 0x779AEF, 1), (0.52, 0x615DC8, 1), (1, 0x42499F, 1)], highlight: 0x9CADFF)
    drawFrontCard(in: context)
    guard let image = context.makeImage(),
          let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
        throw PNGWriteError()
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw PNGWriteError() }
}

guard CommandLine.arguments.count == 2, CommandLine.arguments[1].hasSuffix(".iconset") else {
    FileHandle.standardError.write(Data("Usage: swift draw-app-icon.swift <destination.iconset>\n".utf8))
    exit(64)
}
let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try writeIcon(size: size, to: output.appendingPathComponent("icon_\(size)x\(size).png"))
    try writeIcon(size: size * 2, to: output.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}

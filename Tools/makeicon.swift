import AppKit
import Foundation

// Renders the app iconset. Output: build/AppIcon.iconset, ready for `iconutil -c icns`.

let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1
                 ? CommandLine.arguments[1] : "build/AppIcon.iconset")
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

func arrow(from start: CGPoint, to end: CGPoint, head: CGFloat, in path: NSBezierPath) {
    path.move(to: start)
    path.line(to: end)
    let dir: CGFloat = end.x > start.x ? -1 : 1
    path.move(to: CGPoint(x: end.x + dir * head, y: end.y + head))
    path.line(to: end)
    path.line(to: CGPoint(x: end.x + dir * head, y: end.y - head))
}

func render(size: Int) -> Data? {
    let s = CGFloat(size)
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                     pixelsWide: size, pixelsHigh: size,
                                     bitsPerSample: 8, samplesPerPixel: 4,
                                     hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0),
          let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    ctx.imageInterpolation = .high

    // macOS icons sit inset inside their canvas.
    let inset = s * 0.06
    let rect = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let body = NSBezierPath(roundedRect: rect,
                            xRadius: rect.width * 0.2237,
                            yRadius: rect.width * 0.2237)

    let gradient = NSGradient(starting: NSColor(srgbRed: 0.35, green: 0.31, blue: 0.90, alpha: 1),
                              ending:   NSColor(srgbRed: 0.05, green: 0.62, blue: 0.66, alpha: 1))
    gradient?.draw(in: body, angle: -90)

    // Two arrows: a code moving across, and the old home staying put.
    let w = rect.width
    let x0 = rect.minX + w * 0.26
    let x1 = rect.minX + w * 0.74
    let yTop = rect.minY + w * 0.60
    let yBot = rect.minY + w * 0.40
    let head = w * 0.10

    let glyph = NSBezierPath()
    glyph.lineWidth = max(w * 0.085, 1.2)
    glyph.lineCapStyle = .round
    glyph.lineJoinStyle = .round
    arrow(from: CGPoint(x: x0, y: yTop), to: CGPoint(x: x1, y: yTop), head: head, in: glyph)
    arrow(from: CGPoint(x: x1, y: yBot), to: CGPoint(x: x0, y: yBot), head: head, in: glyph)

    NSColor.white.setStroke()
    glyph.stroke()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let variants: [(name: String, px: Int)] = [
    ("icon_16x16",      16),  ("icon_16x16@2x",    32),
    ("icon_32x32",      32),  ("icon_32x32@2x",    64),
    ("icon_128x128",   128),  ("icon_128x128@2x", 256),
    ("icon_256x256",   256),  ("icon_256x256@2x", 512),
    ("icon_512x512",   512),  ("icon_512x512@2x", 1024),
]

var wrote = 0
for v in variants {
    guard let data = render(size: v.px) else {
        FileHandle.standardError.write(Data("could not render \(v.name)\n".utf8))
        exit(1)
    }
    try? data.write(to: outDir.appendingPathComponent("\(v.name).png"))
    wrote += 1
}
print("wrote \(wrote) icon variants to \(outDir.path)")

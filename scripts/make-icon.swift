// Renders Resources/AppIcon.icns: the cooling-curve mark on a dark rounded square.
// Usage: swift scripts/make-icon.swift <output.icns>
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources/AppIcon.icns"
let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("Cooldown.iconset")
try? FileManager.default.removeItem(at: tmp)
try! FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)
    let inset = s * 0.09
    let rect = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let shape = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
    NSGradient(colors: [NSColor(red: 0.13, green: 0.14, blue: 0.20, alpha: 1), NSColor(red: 0.05, green: 0.05, blue: 0.08, alpha: 1)])!
        .draw(in: shape, angle: -90)

    // The mark: a cooling curve coming to rest, hot at the top to cool at the bottom in the app's zone colours.
    let m = rect.width * 0.62, ox = rect.midX - m / 2, oy = rect.midY - m / 2
    func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: ox + x * m, y: oy + y * m) }
    let mark = NSImage(size: NSSize(width: s, height: s))
    mark.lockFocus()
    let line = NSBezierPath()
    line.move(to: p(0.15, 0.88))
    line.curve(to: p(0.85, 0.20), controlPoint1: p(0.20, 0.34), controlPoint2: p(0.48, 0.21))
    line.lineWidth = 0.13 * m
    line.lineCapStyle = .round
    NSColor.black.setStroke()
    line.stroke()
    NSColor.black.setFill()
    NSBezierPath(ovalIn: NSRect(x: p(0.85, 0.20).x - 0.11 * m, y: p(0.85, 0.20).y - 0.11 * m, width: 0.22 * m, height: 0.22 * m)).fill()
    // Tint: fill a gradient through what was just drawn.
    NSGraphicsContext.current?.compositingOperation = .sourceAtop
    NSGradient(colors: [NSColor(red: 1.0, green: 0.72, blue: 0.2, alpha: 1), NSColor(red: 0.3, green: 0.9, blue: 0.45, alpha: 1),
                        NSColor(red: 0.35, green: 0.68, blue: 1.0, alpha: 1)], atLocations: [0.15, 0.5, 0.85], colorSpace: .deviceRGB)!
        .draw(in: NSRect(x: ox, y: oy, width: m, height: m), angle: -90)
    mark.unlockFocus()
    mark.draw(in: NSRect(x: 0, y: 0, width: s, height: s))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! render(px).write(to: tmp.appendingPathComponent("icon_\(name).png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", tmp.path, "-o", out]
try! p.run()
p.waitUntilExit()
print(p.terminationStatus == 0 ? "Wrote \(out)" : "iconutil failed")

// Renders Resources/AppIcon.icns: a warm flame on a dark rounded square.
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
    NSGradient(colors: [NSColor(red: 0.16, green: 0.10, blue: 0.22, alpha: 1), NSColor(red: 0.05, green: 0.04, blue: 0.08, alpha: 1)])!
        .draw(in: shape, angle: -90)

    // Soft glow behind the flame.
    let glow = NSGradient(colors: [NSColor(red: 1, green: 0.45, blue: 0.1, alpha: 0.45), NSColor(red: 1, green: 0.45, blue: 0.1, alpha: 0)])!
    glow.draw(in: NSBezierPath(ovalIn: rect.insetBy(dx: rect.width * 0.12, dy: rect.width * 0.12)), relativeCenterPosition: NSPoint(x: 0, y: -0.15))

    let cfg = NSImage.SymbolConfiguration(pointSize: s * 0.46, weight: .semibold)
    if let sym = NSImage(systemSymbolName: "flame.fill", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
        let size = sym.size
        let r = NSRect(x: (s - size.width) / 2, y: (s - size.height) / 2 + s * 0.01, width: size.width, height: size.height)
        // Tint: draw the symbol as a mask, then fill a gradient through it.
        let tinted = NSImage(size: size)
        tinted.lockFocus()
        sym.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.current?.compositingOperation = .sourceAtop
        NSGradient(colors: [NSColor(red: 1.0, green: 0.85, blue: 0.3, alpha: 1), NSColor(red: 1.0, green: 0.42, blue: 0.12, alpha: 1),
                            NSColor(red: 0.92, green: 0.18, blue: 0.25, alpha: 1)])!
            .draw(in: NSRect(origin: .zero, size: size), angle: -90)
        tinted.unlockFocus()
        tinted.draw(in: r)
    }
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

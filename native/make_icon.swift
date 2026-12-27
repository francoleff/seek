import AppKit

let outDir = CommandLine.arguments.dropFirst().first ?? "AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func drawIcon(size: CGFloat) -> NSImage {
    let img = NSImage(size: NSSize(width: size, height: size))
    img.lockFocus()
    let rect = NSRect(x: 0, y: 0, width: size, height: size)
    let plate = NSBezierPath(roundedRect: rect.insetBy(dx: size * 0.06, dy: size * 0.06),
                             xRadius: size * 0.22, yRadius: size * 0.22)
    NSColor(srgbRed: 0.11, green: 0.12, blue: 0.14, alpha: 1).setFill()
    plate.fill()

    let inset = size * 0.22
    let lens = NSBezierPath(ovalIn: NSRect(x: inset, y: inset + size * 0.04, width: size * 0.46, height: size * 0.46))
    NSColor(srgbRed: 0.93, green: 0.94, blue: 0.96, alpha: 1).setStroke()
    lens.lineWidth = max(2, size * 0.055)
    lens.stroke()

    let handle = NSBezierPath()
    handle.move(to: NSPoint(x: size * 0.58, y: size * 0.34))
    handle.line(to: NSPoint(x: size * 0.76, y: size * 0.18))
    handle.lineWidth = max(2.4, size * 0.07)
    handle.lineCapStyle = .round
    NSColor(srgbRed: 0.93, green: 0.94, blue: 0.96, alpha: 1).setStroke()
    handle.stroke()

    img.unlockFocus()
    return img
}

func writePNG(_ image: NSImage, path: String, pixels: Int) {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

let slots: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
]
for (name, px) in slots {
    writePNG(drawIcon(size: CGFloat(px)), path: (outDir as NSString).appendingPathComponent(name), pixels: px)
}

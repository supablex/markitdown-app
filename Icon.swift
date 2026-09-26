// Uygulama simgesini üretir: swift Icon.swift  -> AppIcon.icns
import Cocoa

func render(_ size: CGFloat) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let scale = size / 1024
    let tile = NSRect(x: 100, y: 100, width: 824, height: 824).applying(.init(scaleX: scale, y: scale))
    let path = NSBezierPath(roundedRect: tile, xRadius: 185 * scale, yRadius: 185 * scale)

    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
    shadow.shadowOffset = NSSize(width: 0, height: -10 * scale)
    shadow.shadowBlurRadius = 20 * scale
    shadow.set()
    NSColor.black.setFill()
    path.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGradient(colors: [NSColor(calibratedRed: 0.55, green: 0.36, blue: 0.96, alpha: 1),
                        NSColor(calibratedRed: 0.16, green: 0.45, blue: 0.96, alpha: 1)])!
        .draw(in: path, angle: -60)

    // Markdown işareti: çerçeve içinde "M↓"
    let frame = NSRect(x: tile.midX - 300 * scale, y: tile.midY - 185 * scale, width: 600 * scale, height: 370 * scale)
    let box = NSBezierPath(roundedRect: frame, xRadius: 60 * scale, yRadius: 60 * scale)
    box.lineWidth = 34 * scale
    NSColor.white.setStroke()
    box.stroke()
    let font = NSFont.systemFont(ofSize: 250 * scale, weight: .heavy)
    let rounded = font.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 250 * scale) } ?? font
    let text = NSAttributedString(string: "M↓", attributes: [.font: rounded, .foregroundColor: NSColor.white])
    let t = text.size()
    text.draw(at: NSPoint(x: frame.midX - t.width / 2, y: frame.midY - t.height / 2))

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("MarkItDown.iconset")
try? FileManager.default.removeItem(at: dir)
try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try! render(CGFloat(base)).write(to: dir.appendingPathComponent("icon_\(base)x\(base).png"))
    try! render(CGFloat(base * 2)).write(to: dir.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", dir.path, "-o", "AppIcon.icns"]
try! task.run()
task.waitUntilExit()
print(task.terminationStatus == 0 ? "AppIcon.icns hazır" : "iconutil hatası")

import AppKit

// Render original control tiles at native pixel sizes, with a matching status template.
func draw(_ size: Int, template: Bool) throws {
    let image = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
        bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: image)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    ctx.cgContext.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    func color(_ rgb: Int) -> NSColor {
        .init(
            srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
    func tile(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat, _ shades: [Int]) {
        let path = NSBezierPath(
            roundedRect: .init(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
        if template {
            NSColor.black.setFill()
            path.fill()
            return
        }
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 19
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.shadowOffset = .init(width: 0, height: -12)
        shadow.set()
        color(shades.last!).setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGradient(colors: shades.map(color))!.draw(in: path, angle: -70)
        NSColor.white.withAlphaComponent(0.28).setStroke()
        path.lineWidth = 4
        path.stroke()
    }
    if template {
        tile(56, 58, 400, 270, 115, [])
        tile(56, 420, 400, 546, 126, [])
        tile(568, 696, 400, 270, 115, [])
        tile(568, 58, 400, 546, 126, [])
    } else {
        tile(88, 88, 848, 848, 196, [0x464e6d, 0x1b2038, 0x101324])
        tile(202, 204, 288, 176, 77, [0x98faff, 0x29baff, 0x1589ff])
        tile(202, 424, 288, 396, 98, [0xffffff, 0xcedeff, 0x809cff])
        tile(534, 644, 288, 176, 77, [0xe6e4ff, 0xa994ff, 0x8263ff])
        tile(534, 204, 288, 396, 98, [0x81edff, 0x407fff, 0x4d39ef])
    }
    NSGraphicsContext.restoreGraphicsState()
    let file = template ? "Resources/PultStatus.png" : "Assets/pultkit-icon.png"
    try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: file))
}
try draw(1024, template: false)
try draw(72, template: true)

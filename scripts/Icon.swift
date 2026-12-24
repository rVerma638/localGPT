import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let width = size * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: width,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)!
        let transform = NSAffineTransform()
        transform.scale(by: CGFloat(width) / 1024)
        transform.concat()
        let tile = NSBezierPath(roundedRect: NSRect(x: 98, y: 98, width: 828, height: 828), xRadius: 190, yRadius: 190)
        NSGradient(starting: NSColor(red: 0.47, green: 0.44, blue: 1, alpha: 1),
                   ending: NSColor(red: 0.16, green: 0.12, blue: 0.56, alpha: 1))!.draw(in: tile, angle: -60)
        NSColor.white.setFill()
        NSBezierPath(roundedRect: NSRect(x: 236, y: 335, width: 552, height: 406), xRadius: 146, yRadius: 146).fill()
        let tail = NSBezierPath()
        tail.move(to: NSPoint(x: 355, y: 381))
        tail.line(to: NSPoint(x: 321, y: 244))
        tail.line(to: NSPoint(x: 516, y: 359))
        tail.fill()
        NSColor.systemIndigo.setFill()
        for (x,h) in [(373,95),(479,214),(585,134)] {
            NSBezierPath(roundedRect: NSRect(x: x, y: 538-h/2, width: 66, height: h), xRadius: 33, yRadius: 33).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 1 ? "" : "@2x"
        try bitmap.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}

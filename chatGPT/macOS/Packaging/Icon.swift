import AppKit

// Render the same shape at each native Finder and Dock icon size.
let output = URL(fileURLWithPath: CommandLine.arguments[1])
for points in [16, 32, 128, 256, 512] {
    for scale in 1...2 {
        let pixels = points * scale
        let side = CGFloat(pixels)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            fatalError("Could not allocate icon bitmap")
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: side / 1024, y: side / 1024)
        let rect = NSRect(x: 93, y: 93, width: 838, height: 838)
        let base = NSBezierPath(roundedRect: rect, xRadius: 188, yRadius: 188)
        let gradient = NSGradient(starting: NSColor(srgbRed: 0.12, green: 0.73, blue: 0.62, alpha: 1),
                                  ending: NSColor(srgbRed: 0.01, green: 0.27, blue: 0.25, alpha: 1))
        gradient?.draw(in: base, angle: -90)
        NSColor.white.setStroke()
        let arrow = NSBezierPath()
        arrow.lineWidth = 76
        arrow.lineCapStyle = .round
        arrow.lineJoinStyle = .round
        arrow.move(to: NSPoint(x: 512, y: 751))
        arrow.line(to: NSPoint(x: 512, y: 405))
        arrow.move(to: NSPoint(x: 344, y: 560))
        arrow.line(to: NSPoint(x: 512, y: 392))
        arrow.line(to: NSPoint(x: 680, y: 560))
        arrow.stroke()
        NSColor(srgbRed: 0.57, green: 1, blue: 0.88, alpha: 1).setFill()
        for x in [259, 435, 611] {
            let bar = NSRect(x: CGFloat(x), y: 241, width: 154, height: 66)
            NSBezierPath(roundedRect: bar, xRadius: 23, yRadius: 23).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 1 ? "" : "@2x"
        let path = output.appendingPathComponent("icon_\(points)x\(points)\(suffix).png")
        let data = bitmap.representation(using: .png, properties: [:])!
        try data.write(to: path)
    }
}

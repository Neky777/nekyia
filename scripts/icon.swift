import AppKit

// Drawn in points and rasterized independently at both display scales.
for points in [16,32,128,256,512] {
    for scale in 1...2 {
        let size = points * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0)!
        let gc = NSGraphicsContext(bitmapImageRep: bitmap)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gc
        gc.cgContext.scaleBy(x: CGFloat(size)/1024, y: CGFloat(size)/1024)
        let frame = NSBezierPath(roundedRect: NSRect(x: 94, y: 94, width: 836, height: 836), xRadius: 186, yRadius: 186)
        NSGradient(starting: NSColor(srgbRed: 0.17, green: 0.19, blue: 0.21, alpha: 1),
                   ending: NSColor(white: 0.036, alpha: 1))!.draw(in: frame, angle: -72)
        NSColor.white.withAlphaComponent(0.19).setStroke()
        frame.lineWidth = 5
        frame.stroke()
        let mark = NSBezierPath()
        mark.move(to: NSPoint(x: 320, y: 304))
        mark.line(to: NSPoint(x: 320, y: 720))
        mark.line(to: NSPoint(x: 675, y: 304))
        mark.line(to: NSPoint(x: 675, y: 720))
        mark.lineJoinStyle = .round
        mark.lineWidth = 87
        NSColor(srgbRed: 0.84, green: 0.99, blue: 0.95, alpha: 1).setStroke()
        mark.stroke()
        NSColor(srgbRed: 0.25, green: 0.90, blue: 0.68, alpha: 1).setFill()
        NSBezierPath(rect: NSRect(x: 384, y: 259, width: 122, height: 61)).fill()
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 2 ? "@2x" : ""
        let url = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("icon_\(points)x\(points)\(suffix).png")
        try bitmap.representation(using: .png, properties: [:])!.write(to: url)
    }
}

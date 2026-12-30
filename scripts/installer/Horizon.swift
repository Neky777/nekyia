import AppKit

// Static artwork for the disk image. Finder draws both icons and their
// localized filenames. Keep the middle of the arrow at the icons' y position.
let output = URL(fileURLWithPath: CommandLine.arguments[1])
let width = 680.0, height = 416.0
let mark = NSImage(contentsOfFile: "Resources/Syzygy/Silver.png")!

func gray(_ value: Double = 1, _ alpha: Double = 1) -> NSColor {
    NSColor(srgbRed: value * 0.986, green: value * 0.99, blue: min(1, value * 1.02), alpha: alpha)
}

// Use the same star positions in the 1x and 2x representations.
func draw(scale: Int) throws {
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width) * scale,
        pixelsHigh: Int(height) * scale, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    image.size = NSSize(width: width, height: height)
    let context = NSGraphicsContext(bitmapImageRep: image)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    defer { NSGraphicsContext.restoreGraphicsState() }
    let g = context.cgContext
    g.interpolationQuality = .high

    func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: height - y) }
    func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> CGRect {
        CGRect(x: x - w/2, y: height - y - h/2, width: w, height: h)
    }
    func glow(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double, _ opacity: Double) {
        g.saveGState()
        g.translateBy(x: x, y: height - y)
        g.scaleBy(x: rx, y: ry)
        let colors = [1, 0.5, 0.12, 0].map { gray(1, opacity * $0).cgColor } as CFArray
        let grad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                              colors: colors, locations: [0, 0.22, 0.56, 1])!
        g.drawRadialGradient(grad, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1, options: [])
        g.restoreGState()
    }
    func star(_ x: Double, _ y: Double, _ r: Double, _ alpha: Double = 1) {
        glow(x, y, 4*r, 4*r, alpha*0.19)
        glow(x, y, 1.3*r, 1.3*r, alpha*0.38)
        g.setFillColor(gray(1, alpha).cgColor)
        g.move(to: point(x-1.22*r, y))
        for p in [point(x, y-r), point(x+1.22*r, y), point(x, y+r), point(x-1.22*r, y)] {
            g.addQuadCurve(to: p, control: point(x, y))
        }
        g.fillPath()
    }
    func line(_ points: [CGPoint], _ opacity: Double, _ weight: Double) {
        g.setStrokeColor(gray(1, opacity).cgColor)
        g.setLineWidth(weight)
        g.setLineCap(.round)
        g.setLineJoin(.round)
        g.addLines(between: points)
        g.strokePath()
    }
    func label(_ text: String, _ x: Double, _ y: Double, _ font: NSFont, _ spacing: Double, _ tint: Double) {
        let run = NSAttributedString(string: text, attributes: [
            .font: font, .kern: spacing, .foregroundColor: gray(tint)
        ])
        let size = run.size()
        run.draw(at: point(x - (size.width - spacing)/2, y + size.height/2))
    }
    var seed = 8071
    func random() -> Double {
        seed = seed * 16807 % 2147483647
        return Double(seed) / 2147483647
    }
    func normal() -> Double {
        (random() + random() + random() + random() + random() + random() - 3) * 1.414
    }
    func dust(_ x: Double, _ y: Double, _ diameter: Double, _ alpha: Double) {
        g.setFillColor(red: 0.98, green: 0.99, blue: 1, alpha: alpha)
        g.fillEllipse(in: box(x, y, diameter, diameter))
    }
    g.setFillColor(gray(0.013).cgColor)
    g.fill(CGRect(origin: .zero, size: image.size))
    for _ in 0..<780 {
        let x = random()*width, y = random()*height, value = pow(random(), 3)
        dust(x, y, 0.38 + random()*0.95, 0.12 + 0.60*value)
    }
    glow(340, 344, 415, 148, 0.115)
    glow(340, 328, 260, 75, 0.19)
    glow(340, 327, 148, 32, 0.35)
    for i in 0..<9000 {
        let x = 340 + normal()*150
        let y = 330 + pow((x-340)/365, 2)*68 - abs(normal()) * (i < 1200 ? 5 : 33)
        dust(x, y, random()*1.1 + 0.18, random()*0.22)
    }
    let rim = (0...Int(width)).map { x -> CGPoint in
        let dx = Double(x) - width/2
        return point(Double(x), 1329 - sqrt(1_000_000 - dx*dx))
    }
    g.setFillColor(gray(0.008).cgColor)
    g.addLines(between: rim + [point(width, height), point(0, height)])
    g.fillPath()
    line(rim, 0.66, 0.8)
    line(Array(rim[242...438]), 0.28, 0.65)
    glow(340, 329, 118, 5, 0.7)
    glow(340, 329, 18, 14, 0.55)
    star(340, 329, 6.7)
    for (x, y, r) in [(105.0,152.0,3.5), (169,61,1.8), (530,108,2.0), (599,87,3.2), (443,260,1.9)] {
        star(x, y, r, 0.85)
    }
    mark.draw(in: box(252, 77, 53, 53))
    label("NEKYIA", 368, 77, .systemFont(ofSize: 24, weight: .bold), 5.5, 0.99)
    line([point(279, 201), point(402, 201)], 0.48, 0.85)
    line([point(389, 189), point(402, 201), point(389, 213)], 0.92, 1.3)
    star(340, 201, 9.5)
    // Finder draws dark filenames on custom backgrounds. Back the live labels
    // with silver, leaving room for the optional .app extension.
    let silver = NSGradient(starting: gray(0.80), ending: gray(0.71))!
    for x in [162.0, 518.0] {
        let plate = NSBezierPath(roundedRect: box(x, 272, 106, 22), xRadius: 6, yRadius: 6)
        silver.draw(in: plate, angle: -90)
    }
    label("A home for your agents.", 340, 376, .systemFont(ofSize: 14), 0.1, 0.76)
    let file = scale == 1 ? "Horizon.png" : "Horizon@2x.png"
    try image.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(file))
}
try draw(scale: 1)
try draw(scale: 2)

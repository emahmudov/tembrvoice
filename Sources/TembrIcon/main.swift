import AppKit

let ink = NSColor(srgbRed: 0.082, green: 0.09, blue: 0.11, alpha: 1)

enum AppLogo {
    static let background = rgb(0x151A33)

    static func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    private static func unit(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
        CGRect(x: (x - 100) / 8.24, y: (y - 100) / 8.24, width: w / 8.24, height: h / 8.24)
    }

    private static let bars: [CGRect] = [
        unit(218, 279, 60, 118), unit(306, 234.16, 60, 207.68), unit(394, 262.48, 60, 151.04), unit(478, 253.04, 68, 546.96),
        unit(570, 262.48, 60, 151.04), unit(658, 234.16, 60, 207.68), unit(746, 279, 60, 118),
    ]

    static let mark: CGPath = {
        let p = CGMutablePath()
        for r in bars { p.addRoundedRect(in: r, cornerWidth: r.width / 2, cornerHeight: r.width / 2) }
        return p
    }()

    static func drawIcon(_ c: CGContext) {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let tile = CGPath(roundedRect: CGRect(x: 0, y: 0, width: 100, height: 100), cornerWidth: 23, cornerHeight: 23, transform: nil)
        c.saveGState()
        c.addPath(tile); c.clip()
        let ground = CGGradient(colorsSpace: space, colors: [rgb(0x232A4D), rgb(0x151A33), rgb(0x0B0E1F)] as CFArray,
                                locations: [0, 0.55, 1])!
        c.drawLinearGradient(ground, start: .zero, end: CGPoint(x: 0, y: 100), options: [])
        let glow = CGGradient(colorsSpace: space, colors: [rgb(0x4A5BC4, 0.4), rgb(0x4A5BC4, 0)] as CFArray, locations: [0, 1])!
        let center = CGPoint(x: 412 / 8.24, y: 230 / 8.24)
        c.drawRadialGradient(glow, startCenter: center, startRadius: 0, endCenter: center, endRadius: 500 / 8.24, options: [])
        c.saveGState()
        c.addPath(mark); c.clip()
        let ink = CGGradient(colorsSpace: space, colors: [rgb(0xFF8A5C), rgb(0xFFB3A1), rgb(0xFFF4FB), rgb(0xA8ECFF), rgb(0x4FD8EE)] as CFArray,
                             locations: [0, 0.3, 0.5, 0.7, 1])!
        c.drawLinearGradient(ink, start: CGPoint(x: 118 / 8.24, y: 0), end: CGPoint(x: 706 / 8.24, y: 0), options: [])
        c.restoreGState()
        c.addPath(tile); c.setLineWidth(5 / 8.24); c.replacePathWithStrokedPath(); c.clip()
        let rim = CGGradient(colorsSpace: space, colors: [CGColor(gray: 1, alpha: 0.34), CGColor(gray: 1, alpha: 0.085), CGColor(gray: 1, alpha: 0)] as CFArray,
                             locations: [0, 0.18, 0.55])!
        c.drawLinearGradient(rim, start: .zero, end: CGPoint(x: 0, y: 100), options: [])
        c.restoreGState()
    }

}

func render(_ px: Int, dev: Bool) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px) / 1024
    let body = NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let squircle = NSBezierPath(roundedRect: body, xRadius: 185 * s, yRadius: 185 * s)
    let shadow = NSShadow()
    shadow.shadowBlurRadius = 20 * s
    shadow.shadowOffset = NSSize(width: 0, height: -8 * s)
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
    shadow.set()
    (NSColor(cgColor: AppLogo.background) ?? .systemBlue).setFill()
    squircle.fill()
    NSShadow().set()

    let c = NSGraphicsContext.current!.cgContext
    c.saveGState()
    c.translateBy(x: body.minX, y: body.maxY)
    c.scaleBy(x: body.width / 100, y: -body.height / 100)
    AppLogo.drawIcon(c)
    c.restoreGState()

    if dev {
        NSGraphicsContext.saveGraphicsState()
        squircle.addClip()
        ink.setFill()
        let band = NSRect(x: body.minX, y: body.minY, width: body.width, height: 170 * s)
        band.fill()
        let font = NSFont.systemFont(ofSize: 110 * s, weight: .heavy)
        let text = NSAttributedString(string: "DEV", attributes: [
            .font: font, .foregroundColor: NSColor.white, .kern: 14 * s,
        ])
        let size = text.size()
        text.draw(at: NSPoint(x: band.midX - size.width / 2 + 7 * s, y: band.minY + (band.height - size.height) / 2 + 6 * s))
        NSGraphicsContext.restoreGraphicsState()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let args = Array(CommandLine.arguments.dropFirst())
let dev = args.contains("--dev")
let out = URL(fileURLWithPath: args.first { $0 != "--dev" } ?? "AppIcon.iconset")
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try render(size, dev: dev).write(to: out.appendingPathComponent("icon_\(size)x\(size).png"))
    try render(size * 2, dev: dev).write(to: out.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}

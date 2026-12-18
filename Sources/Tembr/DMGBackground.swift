import AppKit

enum DMGBackground {
    static let size = CGSize(width: 640, height: 520)
    static let appIcon = CGPoint(x: 170, y: 175)
    static let applicationsIcon = CGPoint(x: 470, y: 175)

    private static let ink = NSColor(srgbRed: 0.082, green: 0.09, blue: 0.11, alpha: 1)
    private static let secondary = NSColor(srgbRed: 0.353, green: 0.373, blue: 0.42, alpha: 1)
    private static let orange = NSColor(srgbRed: 0.91, green: 0.376, blue: 0.184, alpha: 1)
    private static let grey = NSColor(srgbRed: 0.42, green: 0.44, blue: 0.5, alpha: 1)

    static func render(to url: URL, scale: Int) throws {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        guard let cg = NSGraphicsContext(bitmapImageRep: rep)?.cgContext else { throw CocoaError(.fileWriteUnknown) }
        cg.translateBy(x: 0, y: size.height)
        cg.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        draw(cg)
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url)
    }

    private static func draw(_ ctx: CGContext) {
        ctx.setFillColor(CGColor(srgbRed: 0.965, green: 0.969, blue: 0.976, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))

        text("Drag \(appDisplayName) into Applications", size: 22, weight: .semibold, color: ink, centerX: size.width / 2, top: 28)
        text("Then open it from Applications or Launchpad", size: 13, weight: .regular, color: secondary, centerX: size.width / 2, top: 62)

        ctx.setStrokeColor(orange.cgColor)
        ctx.setLineWidth(3)
        ctx.setLineCap(.round)
        ctx.setLineDash(phase: 0, lengths: [0.1, 9])
        let y = appIcon.y
        ctx.move(to: CGPoint(x: appIcon.x + 84, y: y))
        ctx.addLine(to: CGPoint(x: applicationsIcon.x - 92, y: y))
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
        ctx.setLineJoin(.round)
        let tip = CGPoint(x: applicationsIcon.x - 80, y: y)
        ctx.move(to: CGPoint(x: tip.x - 11, y: y - 9))
        ctx.addLine(to: tip)
        ctx.addLine(to: CGPoint(x: tip.x - 11, y: y + 9))
        ctx.strokePath()

        openSteps(ctx)
    }

    private static func openSteps(_ ctx: CGContext) {
        text("Once it opens, follow four short steps", size: 15, weight: .semibold, color: ink, centerX: size.width / 2, top: 300)
        text(Brand.env("NOTARIZED") == "1" ? "Notarized by Apple, so it opens with a double-click"
             : "The first time, macOS asks: open System Settings, Privacy & Security, and click Open Anyway",
             size: 12, weight: .regular, color: secondary, centerX: size.width / 2, top: 324)

        let steps: [(title: String, hint: String)] = [
            ("Languages", "Any two languages"),
            ("Google key", "Your own, from Google"),
            ("Virtual mic", "One password prompt"),
            ("Sound test", "Hear what they hear"),
        ]
        let w: CGFloat = 140, gap: CGFloat = 12
        var x = (size.width - w * CGFloat(steps.count) - gap * CGFloat(steps.count - 1)) / 2
        for (i, step) in steps.enumerated() {
            let card = CGRect(x: x, y: 364, width: w, height: 84)
            fill(ctx, card, radius: 12, color: .white, shadow: true)

            let titleAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)]
            let tw = (step.title as NSString).size(withAttributes: titleAttrs).width
            let left = card.midX - (tw + 24) / 2
            let badge = CGRect(x: left, y: card.minY + 22, width: 18, height: 18)
            ctx.setFillColor(orange.cgColor)
            ctx.fillEllipse(in: badge)
            text("\(i + 1)", size: 11, weight: .bold, color: .white, centerX: badge.midX, top: badge.minY + 2)
            text(step.title, size: 13, weight: .semibold, color: ink, x: badge.maxX + 6, top: badge.minY)
            text(step.hint, size: 11, weight: .regular, color: grey, centerX: card.midX, top: card.minY + 50)
            x += w + gap
        }
    }

    private static func fill(_ ctx: CGContext, _ rect: CGRect, radius: CGFloat, color: CGColor, shadow: Bool = false) {
        ctx.saveGState()
        if shadow { ctx.setShadow(offset: CGSize(width: 0, height: 1), blur: 6, color: CGColor(gray: 0, alpha: 0.08)) }
        ctx.setFillColor(color)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.fillPath()
        ctx.restoreGState()
    }

    private static func text(_ s: String, size: CGFloat, weight: NSFont.Weight, color: NSColor, x: CGFloat, top: CGFloat) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color]
        (s as NSString).draw(at: CGPoint(x: x, y: top), withAttributes: attrs)
    }

    private static func text(_ s: String, size: CGFloat, weight: NSFont.Weight, color: NSColor, centerX: CGFloat, top: CGFloat) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color]
        let w = (s as NSString).size(withAttributes: attrs).width
        (s as NSString).draw(at: CGPoint(x: centerX - w / 2, y: top), withAttributes: attrs)
    }
}

import AppKit

@MainActor
enum AboutPanel {
    static func show() {
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }

    private static var credits: NSAttributedString {
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        centered.paragraphSpacing = 6
        let plain: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor, .paragraphStyle: centered,
        ]
        let text = NSMutableAttributedString(string: "Speak your own language in any call.\n", attributes: plain)
        if let licenses = Bundle.main.url(forResource: "Licenses", withExtension: "txt") {
            var link = plain
            link[.link] = licenses
            text.append(NSAttributedString(string: "\nOpen-Source Licenses", attributes: link))
        }
        if let dev = DevBuild.label {
            var secondary = plain
            secondary[.foregroundColor] = NSColor.secondaryLabelColor
            text.append(NSAttributedString(string: "\nDEV · \(dev)", attributes: secondary))
        }
        return text
    }
}

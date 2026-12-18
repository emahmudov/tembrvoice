import AppKit
import Carbon.HIToolbox
import SwiftUI

// MARK: - Meaning colours

enum Tone {
    static let you = dynamic(light: 0xE8602F, dark: 0xFF8A5C, contrast: (0xC2410C, 0xFF9D75))
    static let youText = dynamic(light: 0xC2410C, dark: 0xFF9D75)
    static let them = dynamic(light: 0x0E8FA6, dark: 0x4FD8EE, contrast: (0x0E7490, 0x6FE3F5))
    static let themText = dynamic(light: 0x0E7490, dark: 0x6FE3F5)
    static let idle = dynamic(light: 0x8A8A90, dark: 0x7C7C84)
    static let ok = Color(nsColor: .systemGreen)
    static let alert = Color(nsColor: .systemRed)

    static func dynamic(light: UInt32, dark: UInt32, contrast: (UInt32, UInt32)? = nil) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])
            let isDark = match == .darkAqua || match == .accessibilityHighContrastDarkAqua
            let high = match == .accessibilityHighContrastAqua || match == .accessibilityHighContrastDarkAqua
            var hex = isDark ? dark : light
            if high, let contrast { hex = isDark ? contrast.1 : contrast.0 }
            return NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

struct SideDot: View {
    let them: Bool
    var body: some View {
        Circle().fill(them ? Tone.them : Tone.you).frame(width: 8, height: 8).accessibilityHidden(true)
    }
}

struct CrossLine: View {
    var width: CGFloat = 28
    var body: some View {
        Capsule()
            .fill(LinearGradient(colors: [Tone.you, Tone.them], startPoint: .leading, endPoint: .trailing))
            .frame(width: width, height: 2)
            .accessibilityHidden(true)
    }
}

// MARK: - The T meter

struct TMeter: View {
    enum Mode: Equatable { case ready, listening, translating, off }

    let mode: Mode
    var size: CGFloat = 44
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let xs: [CGFloat] = [218, 306, 394, 570, 658, 746]
    private static let rest: [CGFloat] = [118, 207.68, 151.04, 151.04, 207.68, 118]
    private static let speaking: [CGFloat] = [176, 324, 212, 76, 84, 68]
    private static let hearing: [CGFloat] = [68, 84, 76, 212, 324, 176]

    var body: some View {
        let moving = (mode == .listening || mode == .translating) && !reduceMotion
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: !moving)) { context in
            Canvas { ctx, canvas in
                draw(&ctx, canvas, time: moving ? context.date.timeIntervalSinceReferenceDate : nil)
            }
        }
        .frame(width: size * 604 / 670, height: size)
        .accessibilityElement()
        .accessibilityLabel(label)
    }

    private var label: String {
        switch mode {
        case .ready: "Ready"
        case .listening: "Listening"
        case .translating: "Translating"
        case .off: "Off"
        }
    }

    private func heights(time: Double?) -> [CGFloat] {
        var hs: [CGFloat]
        switch mode {
        case .ready, .off: return Self.rest
        case .listening: hs = Self.speaking
        case .translating: hs = Self.hearing
        }
        guard let time else { return hs }
        let active = mode == .listening ? 0..<3 : 3..<6
        let speeds: [Double] = [7.1, 9.3, 6.2, 8.4, 10.1, 7.7]
        for i in active {
            let wave = 0.5 + 0.5 * sin(time * speeds[i] + Double(i) * 1.7)
            hs[i] *= CGFloat(0.58 + 0.5 * wave)
        }
        return hs
    }

    private func color(bar i: Int) -> Color {
        switch mode {
        case .listening: i < 3 ? Tone.you : Tone.idle
        case .translating: i >= 3 ? Tone.them : Tone.idle
        case .ready, .off: Tone.idle
        }
    }

    private var stemColor: Color {
        switch mode {
        case .listening: Tone.you
        case .translating: Tone.them
        case .ready, .off: Tone.idle
        }
    }

    private func draw(_ ctx: inout GraphicsContext, _ canvas: CGSize, time: Double?) {
        let scale = canvas.height / 670
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -210, y: -150)
        let hs = heights(time: time)
        for (i, x) in Self.xs.enumerated() {
            let rect = CGRect(x: x, y: 338 - hs[i] / 2, width: 60, height: hs[i])
            paint(&ctx, Path(roundedRect: rect, cornerRadius: 30), color(bar: i))
        }
        paint(&ctx, Path(roundedRect: CGRect(x: 478, y: 253.04, width: 68, height: 546.96), cornerRadius: 34), stemColor)
    }

    private func paint(_ ctx: inout GraphicsContext, _ path: Path, _ color: Color) {
        if mode == .off {
            ctx.stroke(path, with: .color(Tone.idle), lineWidth: 18)
        } else {
            ctx.fill(path, with: .color(color))
        }
    }
}

// MARK: - Menu-bar icon

extension BrandImage {
    enum MenuState: Equatable { case off, ready, listening, translating }

    private static func heights(_ state: MenuState) -> [CGFloat] {
        switch state {
        case .off, .ready: [118, 207.68, 151.04, 151.04, 207.68, 118]
        case .listening: [150, 260, 190, 70, 80, 64]
        case .translating: [64, 80, 70, 190, 260, 150]
        }
    }

    static func menuBar(_ state: MenuState, badge: Badge = .none) -> NSImage {
        let hs = heights(state)
        let img = NSImage(size: NSSize(width: 18, height: 16), flipped: true) { _ in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            c.translateBy(x: 1, y: 0.4); c.scaleBy(x: 0.19, y: 0.19); c.translateBy(x: -8, y: -16)
            let path = CGMutablePath()
            func add(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
                let r = CGRect(x: (x - 100) / 8.24, y: (y - 100) / 8.24, width: w / 8.24, height: h / 8.24)
                path.addRoundedRect(in: r, cornerWidth: r.width / 2, cornerHeight: r.width / 2)
            }
            for (x, h) in zip([CGFloat(218), 306, 394, 570, 658, 746], hs) { add(x, 338 - h / 2, 60, h) }
            add(478, 253.04, 68, 546.96)
            c.setFillColor(CGColor(gray: 0, alpha: state == .off ? 0.42 : 1))
            c.addPath(path)
            c.fillPath()
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = appDisplayName
        guard badge == .problem else { return img }
        let marked = NSImage(size: img.size, flipped: false) { rect in
            img.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
            NSColor.labelColor.setFill()
            rect.fill(using: .sourceIn)
            let dot = NSRect(x: rect.maxX - 7.5, y: rect.maxY - 7.5, width: 7.5, height: 7.5)
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(ovalIn: dot.insetBy(dx: -1.5, dy: -1.5)).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            NSColor.systemRed.setFill()
            NSBezierPath(ovalIn: dot).fill()
            return true
        }
        marked.accessibilityDescription = "\(appDisplayName), needs attention"
        return marked
    }
}

// MARK: - Keys

enum TalkKeyName {
    static func short(_ key: Shortcut) -> String {
        guard key.isSolo else { return key.display }
        return key.display.prefix(1).lowercased() + key.display.dropFirst()
    }

    static func long(_ key: Shortcut) -> String { key.isSolo ? "the \(short(key)) key" : key.display }

    static func cap(_ key: Shortcut) -> (symbol: String, word: String) {
        guard key.isSolo else { return (key.display, "") }
        switch key.keyCode {
        case kVK_Option, kVK_RightOption: return ("⌥", "option")
        case kVK_Command, kVK_RightCommand: return ("⌘", "command")
        case kVK_Control, kVK_RightControl: return ("⌃", "control")
        default: return ("🌐", "fn")
        }
    }
}

struct KeyHint: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 11.5, weight: .medium))
            .padding(.horizontal, 6)
            .frame(height: 20)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .controlColor)))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color(nsColor: .separatorColor)))
            .fixedSize()
    }
}

struct BigKey: View {
    let key: Shortcut
    let pressed: Bool
    var body: some View {
        let cap = TalkKeyName.cap(key)
        VStack(alignment: .trailing, spacing: 0) {
            Text(cap.symbol).font(.system(size: key.isSolo ? 16 : 13, weight: key.isSolo ? .regular : .medium))
            Spacer(minLength: 0)
            Text(cap.word).font(.system(size: 10.5, weight: .medium))
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(minWidth: 64, minHeight: 58, maxHeight: 58, alignment: .trailing)
        .fixedSize(horizontal: true, vertical: false)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(pressed ? Tone.you : Color(nsColor: .separatorColor),
                                                                lineWidth: pressed ? 1.5 : 1))
        .shadow(color: pressed ? Tone.you.opacity(0.45) : .black.opacity(0.25), radius: pressed ? 9 : 0, y: pressed ? 0 : 2)
        .offset(y: pressed ? 2 : 0)
        .animation(.easeOut(duration: 0.12), value: pressed)
        .accessibilityElement()
        .accessibilityLabel(pressed ? "\(key.display), held" : key.display)
    }
}

// MARK: - Languages

extension Lang {
    var englishName: String {
        code.contains("-") && !code.hasPrefix("zh")
            ? Locale(identifier: "en").localizedString(forIdentifier: code) ?? TranslationService.englishName(code)
            : TranslationService.englishName(code)
    }
    var menuTitle: String { englishName.caseInsensitiveCompare(name) == .orderedSame ? name : "\(name) — \(englishName)" }
}

enum Languages {
    static var speak: [Lang] { speakLanguages.sorted { $0.englishName < $1.englishName } }

    static func hear(except from: Lang) -> [Lang] {
        var seen = Set<String>()
        return targetLanguages
            .filter { $0.code != from.code && seen.insert($0.code).inserted }
            .sorted { $0.englishName < $1.englishName }
    }

    static func name(of code: String) -> String {
        targetLanguages.first { $0.code == code }?.name ?? TranslationService.englishName(code)
    }

    static func defaultTarget(speaking from: String) -> String {
        let preferred = Locale.preferredLanguages.compactMap { Locale(identifier: $0).language.languageCode?.identifier }
        if let code = preferred.first(where: { code in code != from && targetLanguages.contains { $0.code == code } }) { return code }
        return from == "en" ? "es" : "en"
    }
}

struct LanguageMenu: View {
    let them: Bool
    let options: [Lang]
    let selected: String
    let title: String
    let pick: (Lang) -> Void

    var body: some View {
        Menu {
            Picker(them ? "They hear" : "I speak", selection: Binding(get: { selected }, set: { id in
                if let l = options.first(where: { key($0) == id }) { pick(l) }
            })) {
                ForEach(options, id: \.locale) { l in Text(l.menuTitle).tag(key(l)) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 7) {
                SideDot(them: them)
                Text(title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 5).padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(them ? "They hear \(title)" : "I speak \(title)")
    }

    private func key(_ l: Lang) -> String { them ? l.code : l.locale }
}

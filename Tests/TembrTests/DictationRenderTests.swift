import AppKit
import SwiftUI
import Testing
@testable import Tembr

// MARK: - Pictures of the dictation views (TEMBR_RENDER=1 only, into build/shots)

@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["TEMBR_RENDER"] == "1", "set TEMBR_RENDER=1 to draw the views"))
struct DictationRenderTests {
    private static let folder = LiveCheck.repo.appendingPathComponent("build/shots")

    private func draw<V: View>(_ view: V, size: CGSize, name: String, dark: Bool) throws {
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        let look = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.appearance = look
        let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -10_000, y: -10_000), size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = look
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let url = Self.folder.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")
        try #require(rep.representation(using: .png, properties: [:])).write(to: url)
        window.orderOut(nil)
    }

    private func store() -> UserDefaults {
        let name = "dictation-render-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func indicator() throws {
        let level = DictationLevel()
        for v: Float in [0.004, 0.03, 0.12, 0.06, 0.02] { level.push(v) }
        let states: [(String, DictationIndicator.Shown)] = [
            ("starting", .starting), ("listening", .listening(nil)), ("listening-write-in", .listening("Types in Japanese")),
            ("silent", .silent), ("writing", .writing(nil)), ("translating", .writing("Russian")), ("done", .done(nil)),
            ("done-kept", .done(Dictation.keptNote)),
            ("copied", .notice(Dictation.copiedMessage(.nothingFocused), problem: false)),
            ("moved", .notice(Dictation.copiedMessage(.moved), problem: false)),
            ("problem", .notice(DictationTrouble.message(nil, kept: true), problem: true)),
        ]
        for (name, shown) in states {
            let state = DictationIndicator.State()
            state.shown = shown
            for dark in [false, true] {
                try draw(DictationPill(state: state, level: level), size: DictationIndicator.size, name: "dictation-pill-\(name)", dark: dark)
            }
        }
    }

    @Test func copyModePanelKeepsTheRecoveryLinks() async throws {
        let rig = DictationRig()
        await rig.hold()
        await rig.release()
        await rig.answer("Kept for later.")
        await rig.hold()
        rig.streams.last?.send(.closed("The network connection was lost."))
        await rig.settle()
        rig.dictation.keyUp()
        #expect(rig.dictation.canRetry && rig.dictation.lastText != nil)
        for dark in [false, true] {
            try draw(DictationPanelLine(dictation: rig.dictation, settings: rig.settings).padding(.horizontal, 16).frame(width: 340),
                     size: CGSize(width: 340, height: 150), name: "dictation-panel-recovery", dark: dark)
        }
    }

    @Test func settingsAndPanel() throws {
        let off = DictationSettings(defaults: store(), talkKey: .rightOption)
        let on = DictationSettings(defaults: store(), talkKey: .rightOption)
        on.enabled = true
        on.writeIn = "es"
        for (name, settings) in [("off", off), ("on", on)] {
            let dictation = Dictation(settings: settings)
            dictation.googleKey = { "render" }
            let form = Form {
                DictationSection(dictation: dictation, settings: settings) { KeyHint(text: settings.key.display) }
            }
            .formStyle(.grouped)
            .frame(width: 640)
            for dark in [false, true] {
                try draw(form, size: CGSize(width: 640, height: name == "on" ? 600 : 200), name: "dictation-settings-\(name)", dark: dark)
                try draw(DictationPanelLine(dictation: dictation, settings: settings).padding(.horizontal, 16).frame(width: 340),
                         size: CGSize(width: 340, height: 110), name: "dictation-panel-\(name)", dark: dark)
            }
        }
    }
}

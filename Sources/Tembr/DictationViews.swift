import AppKit
import Carbon.HIToolbox
import SwiftUI

// MARK: - The floating indicator

@MainActor
final class DictationIndicator {
    enum Shown: Equatable {
        case starting
        case listening(String?)
        case silent
        case writing(String?)
        case done
        case notice(String, problem: Bool)
    }

    final class State: ObservableObject {
        @Published var shown: Shown?
    }

    static let size = CGSize(width: 480, height: 84)
    static let lift: CGFloat = 36

    let state = State()
    let level: DictationLevel
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?

    init(level: DictationLevel) { self.level = level }

    var isShown: Bool { panel?.isVisible ?? false }

    func show(_ shown: Shown, for seconds: Double? = nil) {
        hideWork?.cancel()
        hideWork = nil
        state.shown = shown
        let panel = self.panel ?? make()
        self.panel = panel
        place(panel)
        panel.orderFrontRegardless()
        announce(shown)
        guard let seconds else { return }
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.hide() } }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func hide() {
        hideWork?.cancel()
        hideWork = nil
        state.shown = nil
        panel?.orderOut(nil)
    }

    private func make() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.contentView = NSHostingView(rootView: DictationPill(state: state, level: level))
        return panel
    }

    private func place(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else { return }
        let area = screen.visibleFrame
        panel.setFrame(NSRect(x: area.midX - Self.size.width / 2, y: area.minY + Self.lift,
                              width: Self.size.width, height: Self.size.height), display: true)
    }

    private func announce(_ shown: Shown) {
        let text: String
        switch shown {
        case .listening: text = "Listening"
        case .silent: text = DictationPill.silentText
        case .notice(let notice, _): text = notice
        case .starting, .writing, .done: return
        }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

struct DictationPill: View {
    @ObservedObject var state: DictationIndicator.State
    let level: DictationLevel

    static let silentText = "No sound from the microphone. Check it in Tembr Settings, Microphones."

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            if let shown = state.shown {
                content(shown)
                    .font(.system(size: 13))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Color(nsColor: .windowBackgroundColor)))
                    .overlay(Capsule().strokeBorder(Color(nsColor: .separatorColor)))
                    .shadow(color: .black.opacity(0.22), radius: 10, y: 3)
                    .padding(.bottom, 12)
                    .accessibilityElement(children: .combine)
            }
        }
        .frame(width: DictationIndicator.size.width, height: DictationIndicator.size.height)
    }

    @ViewBuilder private func content(_ shown: DictationIndicator.Shown) -> some View {
        switch shown {
        case .starting:
            HStack(spacing: 10) {
                DictationBars(level: level, color: Tone.idle)
                Text("Starting the microphone…").foregroundStyle(.secondary)
            }
        case .listening(let note):
            HStack(spacing: 10) {
                DictationBars(level: level)
                Text("Listening").fontWeight(.medium).foregroundStyle(Tone.youText)
                Text([note, "esc to stop"].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
        case .silent:
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                DictationBars(level: level)
                Text(Self.silentText).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 420)
        case .done:
            Label("Done", systemImage: "checkmark.circle.fill").fontWeight(.medium).foregroundStyle(Tone.ok)
        case .writing(let language):
            HStack(spacing: 9) {
                ProgressView().controlSize(.small)
                Text(language.map { "Writing in \($0)…" } ?? "Writing…").fontWeight(.medium)
            }
        case .notice(let text, let problem):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: problem ? "exclamationmark.triangle.fill" : "info.circle")
                    .foregroundStyle(problem ? Tone.alert : Color.secondary)
                Text(text).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 420)
        }
    }
}

struct DictationBars: View {
    let level: DictationLevel
    var color: Color = Tone.you
    var height: CGFloat = 16

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20)) { _ in
            let values = level.recent
            HStack(spacing: 2.5) {
                ForEach(values.indices, id: \.self) { i in
                    Capsule().fill(color).frame(width: 3, height: max(4, CGFloat(values[i]) * height))
                }
            }
            .frame(height: height)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Settings

struct DictationSection<KeyField: View>: View {
    @ObservedObject var dictation: Dictation
    @ObservedObject var settings: DictationSettings
    @ViewBuilder var keyField: KeyField

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { settings.enabled }, set: { dictation.setEnabled($0) })) {
                Text("Dictation")
                Text("Hold a key and speak. Tembr types what you say into any app, where your cursor is.")
            }
            if settings.enabled {
                if let issue = dictation.issue { issueRow(issue) }
                LabeledContent {
                    keyField
                } label: {
                    Text("Hold to dictate")
                    Text("Let go to type the text. esc stops without typing anything.")
                }
                Picker(selection: $settings.language) {
                    Text("Any language").tag("")
                    Divider()
                    ForEach(Languages.speak, id: \.locale) { Text($0.menuTitle).tag($0.locale) }
                } label: {
                    Text("I speak")
                    Text(settings.language.isEmpty ? "Tembr finds the language by itself. If you mix in English words, choosing your language makes fewer mistakes."
                         : "English words in between are understood too.")
                }
                Picker(selection: $settings.writeIn) {
                    Text("Same language").tag("")
                    Divider()
                    ForEach(Self.writeLanguages, id: \.code) { Text($0.menuTitle).tag($0.code) }
                } label: {
                    Text("Write in")
                    Text(settings.writeInName.map { "Speak any language and get the text in \($0). It takes about a second longer." }
                         ?? "The text comes out in the language you speak.")
                }
                Toggle(isOn: $settings.exactWords) {
                    Text("Keep my exact words")
                    Text(settings.exactWords ? "Every word as you said it, with ums and repeats."
                         : "Off: Google adds punctuation and leaves out ums, repeats and words you take back. Say “new line” to start a new line.")
                }
                Toggle(isOn: $settings.sounds) {
                    Text("Sounds")
                    Text("A soft sound when dictation starts and stops.")
                }
            }
        } header: {
            Text("Dictation")
        } footer: {
            Text("While you hold the key, your voice goes from this Mac to Google to be written down, and the words in your list help it spell names. Tembr saves nothing: only your last dictation stays in memory, for Paste last dictation, until Tembr quits.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    static var writeLanguages: [Lang] {
        var seen = Set<String>()
        return targetLanguages.filter { seen.insert($0.code).inserted }.sorted { $0.englishName < $1.englishName }
    }

    private func issueRow(_ issue: DictationIssue) -> some View {
        LabeledContent {
            if issue != .noKey && issue != .keyTaken { Button(issue.fix) { dictation.fix(issue) } }
        } label: {
            Label {
                Text(issue.title)
                Text(issue == .noKey ? "Add it under Google key above. Google writes down what you say."
                     : issue == .keyTaken ? "Pick another key below." : issue.detail)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tone.alert)
            }
        }
    }
}

// MARK: - Menu-bar panel

struct DictationPanelLine: View {
    @ObservedObject var dictation: Dictation
    @ObservedObject var settings: DictationSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Dictation").font(.system(size: 13))
                    caption
                }
                Spacer()
                Toggle("Dictation", isOn: Binding(get: { settings.enabled }, set: { dictation.setEnabled($0) }))
                    .toggleStyle(.switch).labelsHidden()
                    .help(settings.enabled ? "Turn dictation off" : "Turn dictation on")
            }
            if let issue = dictation.issue {
                Button(issue.fix) { dictation.fix(issue) }
            } else if settings.enabled, dictation.canRetry || dictation.lastText != nil {
                HStack(spacing: 14) {
                    if dictation.canRetry { Button("Try again") { dictation.retry() } }
                    if dictation.lastText != nil { Button("Paste last dictation") { dictation.pasteLast() } }
                }
                .buttonStyle(.link)
                .font(.system(size: 12))
            }
        }
        .padding(.top, 12)
        .overlay(alignment: .top) { Divider() }
        .padding(.top, 12)
    }

    @ViewBuilder private var caption: some View {
        Group {
            if !settings.enabled {
                Text("Type by voice in any app")
            } else if let issue = dictation.issue {
                Label {
                    Text(issue.title).foregroundStyle(.primary)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tone.alert)
                }
                if issue == .accessibility { Text(issue.detail) }
            } else {
                switch dictation.phase {
                case .listening: Text("Listening…").foregroundStyle(Tone.youText)
                case .writing, .translating: Text("Writing…")
                case .idle:
                    HStack(spacing: 4) {
                        Text("Hold")
                        KeyHint(text: TalkKeyName.short(settings.key))
                        Text(settings.writeInName.map { "to type in \($0)" } ?? "to type by voice")
                    }
                }
            }
        }
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - End of setup

struct DictationSetupNote: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: DictationSettings

    var body: some View {
        if !settings.enabled {
            HStack(spacing: 8) {
                Image(systemName: "text.cursor").foregroundStyle(Tone.youText)
                Text("Tembr can also type what you say in any app. Turn on Dictation in Settings whenever you want it.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Open Settings") { model.openSettings() }.buttonStyle(.link)
            }
            .font(.system(size: 12.5))
            .frame(maxWidth: 608, alignment: .leading)
        }
    }
}

// MARK: - Wiring and debug commands

extension AppModel {
    func setUpDictation() {
        dictation.googleKey = { GoogleKey.read() }
        dictation.terms = { [weak self] in self?.vocabulary.terms.map(\.word) ?? [] }
        dictation.inputDevice = { [weak self] in self?.systemMic.recordingDevice }
        dictation.talking = { [weak self] in self?.speakPhase == .listening }
        dictation.talkKey = { [weak self] in self?.settings.talkKey ?? .defaultTalk }
        dictation.openSettings = { [weak self] in self?.openSettings() }
        dictation.holdChanged = { [weak self] held in
            if held { self?.speak.pauseForward(.dictation) } else { self?.speak.resumeForward(.dictation) }
        }
        dictation.apply()
    }

    func dictationDebug(_ command: String, _ arg: String) {
        switch command {
        case "dictation":
            dictation.setEnabled(arg != "off")
        case "dictationKey":
            let key = arg == "right" ? Shortcut(keyCode: kVK_RightCommand, modifiers: 0) : Shortcut(stored: arg)
            let refusal = key.map { setShortcut($0, for: .dictation) } ?? "bad shortcut"
            if let refusal { debugFail("dictationKey \(arg): \(refusal)", code: "refused") }
        case "dictationOption":
            for pair in arg.split(separator: ",") {
                let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
                guard kv.count == 2 else { continue }
                switch kv[0] {
                case "exact": dictation.settings.exactWords = kv[1] == "on"
                case "sounds": dictation.settings.sounds = kv[1] == "on"
                case "language": dictation.settings.language = kv[1] == "auto" ? "" : kv[1]
                case "writeIn": dictation.settings.writeIn = kv[1] == "same" ? "" : kv[1]
                default: debugFail("dictationOption: unknown \(kv[0])", code: "bad_argument")
                }
            }
        case "dictationShow":
            if arg == "off" { dictation.indicator.hide() } else { dictation.indicator.show(Self.indicatorState(arg, dictation), for: 5) }
        case "dictationRender":
            let parts = arg.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return debugFail("dictationRender: use <state>=<png>", code: "bad_argument") }
            let state = DictationIndicator.State()
            state.shown = Self.indicatorState(parts[0], dictation)
            dictation.level.push(0.05)
            renderView(DictationPill(state: state, level: dictation.level), size: DictationIndicator.size, to: parts[1])
        case "dictationPasteLast": dictation.pasteLast()
        case "dictationRetry": dictation.retry()
        case "dictateFile":
            dictation.dictate(file: URL(fileURLWithPath: arg))
        case "dictationState":
            DebugRun.reply?.data = dictation.debugState()
            debugLog("dictation state: \(dictation.debugState())")
        default:
            debugFail("unknown debug command: \(command)", code: "unknown_command")
        }
    }

    private static func indicatorState(_ name: String, _ dictation: Dictation) -> DictationIndicator.Shown {
        switch name {
        case "starting": .starting
        case "listening": .listening(dictation.settings.writeInName.map { "Types in \($0)" })
        case "silent": .silent
        case "writing": .writing(dictation.settings.writeInName)
        case "done": .done
        case "problem": .notice("Couldn't reach Google. Your words are kept: open Tembr in the menu bar and choose Try again.", problem: true)
        case "tap": .notice("Hold the key while you speak, then let go.", problem: false)
        default: .notice(Dictation.copiedMessage(.notText), problem: false)
        }
    }
}

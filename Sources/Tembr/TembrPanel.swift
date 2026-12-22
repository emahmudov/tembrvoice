import AppKit
import SwiftUI

// MARK: - What stops people from hearing you

enum InterpretIssue: Equatable {
    case setup, noKey, micDenied, keyPermission, noVirtualMic
    case callApp(name: String, bundleID: String, mic: String)

    var title: String {
        switch self {
        case .setup: "Finish setting up Tembr"
        case .noKey: "Add your Google key"
        case .micDenied: "Tembr can't use your microphone"
        case .keyPermission: "The talk key needs permission"
        case .noVirtualMic: "BlackHole 2ch isn't installed"
        case .callApp(let name, _, _): "\(name) can't hear Tembr"
        }
    }

    var detail: String {
        switch self {
        case .setup: "A few steps are left before people can hear you."
        case .noKey: "Tembr needs it to translate what you say."
        case .micDenied: "Allow it in System Settings, under Privacy & Security, Microphone."
        case .keyPermission: "Turn on Tembr under Privacy & Security, Input Monitoring."
        case .noVirtualMic: "Your call app hears you and the translation through it."
        case .callApp(_, _, let mic): mic.isEmpty ? "Choose BlackHole 2ch as its microphone." : "It is using \(mic). Choose BlackHole 2ch there."
        }
    }

    var fix: String {
        switch self {
        case .setup: "Continue setup"
        case .noKey: "Add key"
        case .micDenied, .keyPermission: "Open System Settings"
        case .noVirtualMic: "Install BlackHole 2ch"
        case .callApp: "Show me how"
        }
    }
}

extension AppModel {
    var callUsers: [MicUser] { micUsers.filter { CallApps.known.contains($0.bundleID) || $0.state == .virtualMic } }

    var interpretIssue: InterpretIssue? {
        if !setupDone { return .setup }
        if GoogleKey.read() == nil { return .noKey }
        if micStatus == .denied || micStatus == .restricted { return .micDenied }
        if talkNeedsPermission { return .keyPermission }
        if virtualMic == nil { return .noVirtualMic }
        if let user = CallApps.unheard(micUsers) {
            var mic = ""
            if case .otherMic(let name) = user.state { mic = name }
            return .callApp(name: user.name, bundleID: user.bundleID, mic: mic)
        }
        return nil
    }

    var hearingApp: String? { VoiceForward.callApp(micUsers)?.name }

    var forwardingApp: String? { forwardingTo.map { $0.isEmpty ? "Your call app" : $0 } }

    var targetCode: String { settings.speakTo == "room" ? speak.targetCode : settings.speakTo }

    func fix(_ issue: InterpretIssue) {
        switch issue {
        case .setup: openOnboarding?()
        case .noKey: openSettings()
        case .micDenied: openMicrophoneSettings()
        case .keyPermission: allowTalkKey()
        case .noVirtualMic: installer.next()
        case .callApp(let name, let bundleID, let mic):
            callGuide = CallGuide(name: name, bundleID: bundleID, mic: mic)
            openSettings()
        }
    }

    func pickSpeak(_ lang: Lang) {
        settings.speakFrom = lang.locale
        if targetCode == lang.code { settings.speakTo = Languages.defaultTarget(speaking: lang.code) }
        if settings.target != lang.code { targetSelection = lang.code }
        followTheirLanguage()
        speakFromChanged()
    }

    func pickHear(_ lang: Lang) {
        settings.speakTo = lang.code
        followTheirLanguage()
        speakFromChanged()
    }

    func setInterpreting(_ on: Bool) {
        if on && !setupDone { openOnboarding?(); return }
        enableSpeaking(on)
    }

    func hideUnfinishedFeatures() {
        if settings.speakHandsFree { settings.speakHandsFree = false }
        if settings.displayMode == "notes" { settings.displayMode = "bar" }
        if settings.listenSource != "system" { settings.listenSource = "system" }
        if settings.speakerVoices { settings.speakerVoices = false }
        if settings.askNames { settings.askNames = false }
        if settings.speakerMemory { settings.speakerMemory = false }
        if settings.speakTo == "room" { settings.speakTo = Languages.defaultTarget(speaking: settings.speakFromLang.code) }
        if settings.displayMode != "bar" { settings.displayMode = "bar" }
        followTheirLanguage()
    }
}

enum RenderLook {
    @MainActor static var name: NSAppearance.Name?
}

extension AppModel {
    func renderView<V: View>(_ view: V, size: CGSize?, to path: String) {
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        if let look = RenderLook.name { host.appearance = NSAppearance(named: look) }
        let fit = size ?? host.fittingSize
        let w = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: fit.width, height: fit.height),
                         styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        if let look = RenderLook.name { w.appearance = NSAppearance(named: look) }
        w.contentView = host
        w.orderBack(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            w.orderOut(nil)
            debugLog("render: \(path) \(Int(fit.width))x\(Int(fit.height))")
        }
    }
}

struct CallGuide: Identifiable, Equatable {
    let name: String
    let bundleID: String
    let mic: String
    var id: String { bundleID }
}

// MARK: - Panel

struct TembrPanel: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: AppSettings

    private var meterMode: TMeter.Mode {
        guard settings.speakEnabled else { return .off }
        if model.interpretIssue != nil { return .ready }
        switch model.speakPhase {
        case .idle: return .ready
        case .listening: return .listening
        case .translating, .speaking: return .translating
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            pair
            if model.forwardNotice { voiceNotice.padding(.top, 12) }
            state.padding(.top, 14)
            if settings.speakEnabled, model.interpretIssue == nil { lastSentence }
            subtitles
            DictationPanelLine(dictation: model.dictation, settings: model.dictation.settings)
            footer
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 6)
        .frame(width: 340, alignment: .leading)
    }

    private var pair: some View {
        HStack(spacing: 4) {
            LanguageMenu(them: false, options: Languages.speak, selected: settings.speakFrom,
                         title: settings.speakFromLang.name) { model.pickSpeak($0) }
            CrossLine(width: 26)
            LanguageMenu(them: true, options: Languages.hear(except: settings.speakFromLang), selected: model.targetCode,
                         title: Languages.name(of: model.targetCode)) { model.pickHear($0) }
            Spacer(minLength: 8)
            Toggle("Interpreting", isOn: Binding(get: { settings.speakEnabled }, set: { model.setInterpreting($0) }))
                .toggleStyle(.switch).labelsHidden()
                .help(settings.speakEnabled ? "Turn interpreting off" : "Turn interpreting on")
        }
        .padding(.horizontal, -5)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Interpreting from \(settings.speakFromLang.name) to \(Languages.name(of: model.targetCode))")
    }

    @ViewBuilder private var state: some View {
        HStack(alignment: .center, spacing: 13) {
            TMeter(mode: meterMode)
            VStack(alignment: .leading, spacing: 3) {
                headline
                subline
            }
        }
        if let issue = model.interpretIssue, settings.speakEnabled || issue == .setup {
            HStack(spacing: 8) {
                Button(issue.fix) { model.fix(issue) }.buttonStyle(.borderedProminent)
                if case .callApp(_, let bundleID, _) = issue {
                    Button("Open app") { model.openApp(bundleID) }
                }
            }
            .controlSize(.regular)
            .padding(.leading, 53).padding(.top, 10)
        }
    }

    @ViewBuilder private var headline: some View {
        let key = TalkKeyName.short(settings.talkKey)
        if !settings.speakEnabled {
            Text("Interpreting is off").font(.system(size: 15, weight: .semibold))
        } else if let issue = model.interpretIssue {
            Label {
                Text(issue.title).font(.system(size: 15, weight: .semibold))
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tone.alert)
            }
            .labelStyle(.titleAndIcon)
        } else {
            switch meterMode {
            case .listening: Text("Listening…").font(.system(size: 15, weight: .semibold)).foregroundStyle(Tone.youText)
            case .translating: Text("Translating…").font(.system(size: 15, weight: .semibold)).foregroundStyle(Tone.themText)
            default:
                HStack(spacing: 5) {
                    Text("Hold")
                    KeyHint(text: key)
                    Text("to speak")
                }
                .font(.system(size: 15, weight: .semibold))
            }
        }
    }

    @ViewBuilder private var subline: some View {
        Group {
            if !settings.speakEnabled {
                if let app = model.forwardingApp {
                    Text("\(app) still hears your own voice. Turn interpreting on to speak with \(TalkKeyName.long(settings.talkKey)).")
                } else {
                    Text("Turn it on to speak with \(TalkKeyName.long(settings.talkKey)).")
                }
            } else if let issue = model.interpretIssue {
                Text(issue.detail)
            } else {
                switch meterMode {
                case .listening: Text("Let go when you finish.")
                case .translating: Text("They are hearing it in \(Languages.name(of: model.targetCode)).")
                default:
                    if let app = model.forwardingApp ?? model.hearingApp {
                        Label {
                            Text(model.forwardingTo != nil ? "\(app) hears your own voice between translations."
                                 : "\(app) hears the translation")
                        } icon: {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(Tone.ok)
                        }
                    } else {
                        Text("In your call app, choose BlackHole 2ch as the microphone.")
                    }
                }
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var voiceNotice: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "waveform").font(.system(size: 13)).foregroundStyle(Tone.youText).padding(.top, 1)
            VStack(alignment: .leading, spacing: 8) {
                Text("New: between translations, the call now hears your own voice. Turn it off in Settings › Microphones › Pass my voice to the call.")
                    .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button("OK") { model.dismissForwardNotice() }
                    Button("Settings…") {
                        model.dismissForwardNotice()
                        model.settingsScroll = TembrSettingsView.microphonesID
                        model.openSettings()
                    }
                    .buttonStyle(.borderless)
                }
                .controlSize(.small)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Tone.you.opacity(0.1)))
        .accessibilityElement(children: .contain)
    }

    private var lastSentence: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(meterMode == .translating ? "Now" : "Last sentence").font(.system(size: 11.5)).foregroundStyle(.secondary)
                Spacer()
                if !model.spokenTranslation.isEmpty {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(model.spokenTranslation, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc").font(.system(size: 11))
                    }
                    .buttonStyle(.borderless)
                    .help("Copy the translation")
                    .accessibilityLabel("Copy the translation")
                }
            }
            if model.spokenSource.isEmpty && model.spokenTranslation.isEmpty {
                Text("Your first sentence will show here.").font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                if !model.spokenSource.isEmpty {
                    line(model.spokenSource, them: false)
                }
                if !model.spokenTranslation.isEmpty {
                    line(model.spokenTranslation, them: true)
                }
            }
        }
        .padding(.top, 13)
        .overlay(alignment: .top) { Divider() }
        .padding(.top, 15)
    }

    private func line(_ text: String, them: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            SideDot(them: them).alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            Text(text)
                .font(.system(size: them ? 13.5 : 12))
                .foregroundStyle(them ? .primary : .secondary)
                .lineLimit(3)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(them ? "They heard: \(text)" : "You said: \(text)")
    }

    private var subtitles: some View {
        VStack(alignment: .leading, spacing: 6) {
            SubtitleRow(model: model, settings: settings)
            if !model.subtitleChoice { TranscriptFolderMenu(model: model, exporter: model.folderExport, compact: true) }
        }
        .padding(.top, 12)
        .overlay(alignment: .top) { Divider() }
        .padding(.top, 12)
    }

    private var footer: some View {
        HStack {
            Button("Settings…") { model.openSettings() }
            Spacer()
            Button("Quit Tembr") { NSApp.terminate(nil) }
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.primary)
        .padding(.vertical, 8)
        .overlay(alignment: .top) { Divider() }
        .padding(.top, 10)
    }
}

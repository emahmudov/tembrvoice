import AppKit
import AVFoundation
import SwiftUI

// MARK: - First run

struct FirstRunView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: AppSettings
    @ObservedObject var installer: VirtualMicInstaller
    @ObservedObject var tester: SpeakTester
    var finish: () -> Void

    @State var step = 1
    var rendering = false
    @State private var skippedTest = false

    static let size = CGSize(width: 720, height: 548)

    private var keyReady: Bool {
        guard GoogleKey.read() != nil else { return false }
        guard let last = GoogleKey.lastCheck else { return true }
        return last.check == .works || last.check == .offline
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            VStack(spacing: 0) {
                PathStrip(model: model, settings: settings, step: step, testPassed: testPassed)
                Divider()
                VStack(alignment: .leading, spacing: 0) {
                    Text("Step \(step) of 4").font(.system(size: 12)).foregroundStyle(.secondary).padding(.bottom, 5)
                    switch step {
                    case 1: languages
                    case 2: googleKey
                    case 3: virtualMic
                    default: soundTest
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 56).padding(.top, 22)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                footer
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .onAppear { if !rendering { chooseDefaults() } }
    }

    private var testPassed: Bool { tester.phase == .done && tester.result?.passed == true }

    private func title(_ text: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text).font(.system(size: 24, weight: .semibold))
            Text(body).font(.system(size: 14)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 570, alignment: .leading)
        }
    }

    private func chooseDefaults() {
        if settings.speakTo == "room" || settings.speakTo == settings.speakFromLang.code {
            settings.speakTo = Languages.defaultTarget(speaking: settings.speakFromLang.code)
        }
        if settings.target != settings.speakFromLang.code { model.targetSelection = settings.speakFromLang.code }
        if let key = GoogleKey.read(), GoogleKey.lastCheck == nil {
            Task {
                GoogleKey.remember(await GoogleKey.check(key))
                model.objectWillChange.send()
            }
        }
    }

    // MARK: Step 1

    private var languages: some View {
        VStack(alignment: .leading, spacing: 0) {
            title("Choose your languages", "Speak your own language in any call. The other side hears the translation in the voice you choose.")
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
                GridRow {
                    HStack(spacing: 8) { SideDot(them: false); Text("I speak") }
                    Picker("I speak", selection: Binding(get: { settings.speakFrom }, set: { locale in
                        if let l = speakLanguages.first(where: { $0.locale == locale }) { model.pickSpeak(l) }
                    })) {
                        ForEach(Languages.speak, id: \.locale) { Text($0.menuTitle).tag($0.locale) }
                    }
                    .labelsHidden().frame(width: 280)
                }
                GridRow {
                    HStack(spacing: 8) { SideDot(them: true); Text("They hear") }
                    Picker("They hear", selection: Binding(get: { model.targetCode }, set: { code in
                        if let l = targetLanguages.first(where: { $0.code == code }) { model.pickHear(l) }
                    })) {
                        ForEach(Languages.hear(except: settings.speakFromLang), id: \.code) { Text($0.menuTitle).tag($0.code) }
                    }
                    .labelsHidden().frame(width: 280)
                }
                GridRow {
                    HStack(spacing: 8) { SideDot(them: true); Text("Voice") }
                    Picker("Voice", selection: $settings.speakVoice) {
                        if settings.speakVoice == nil { Text("Choose…").tag(SpeakVoice?.none) }
                        ForEach(SpeakVoice.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                    }
                    .labelsHidden().frame(width: 280)
                }
            }
            .font(.system(size: 13))
            .padding(.top, 24)
            Text("A voice like yours copies how you sound, but it can change between sentences.")
                .font(.system(size: 12)).foregroundStyle(.secondary).padding(.top, 12)
            Text("You can change the languages any time from the Tembr icon in the menu bar, and the voice in Settings.")
                .font(.system(size: 12)).foregroundStyle(.secondary).padding(.top, 18)
        }
    }

    // MARK: Step 2

    private var googleKey: some View {
        VStack(alignment: .leading, spacing: 0) {
            title("Add your Google key", "Tembr translates with Google's live interpreter, using your own key. Your voice goes straight from this Mac to Google, and Google bills you directly.")
            VStack(alignment: .leading, spacing: 11) {
                numbered(1, "Open Google AI Studio and sign in with your Google account.") {
                    Button {
                        NSWorkspace.shared.open(GoogleKey.page)
                    } label: {
                        Label("Open Google AI Studio", systemImage: "arrow.up.right.square")
                    }
                }
                numbered(2, "Click Create API key, then copy the key.") { EmptyView() }
                numbered(3, GoogleKey.read() == nil ? "Paste the key here." : "A key is saved. Paste another one to replace it.") { EmptyView() }
                GoogleKeyEntry(model: model).padding(.leading, 30)
                if GoogleKey.read() != nil, let last = GoogleKey.lastCheck {
                    Label {
                        Text(last.check.message)
                    } icon: {
                        Image(systemName: last.check == .works ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(last.check == .works ? Tone.ok : last.check == .offline ? Color.secondary : Tone.alert)
                    }
                    .font(.system(size: 12.5)).padding(.leading, 30)
                }
            }
            .padding(.top, 20)
            Spacer(minLength: 12)
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: "lock").foregroundStyle(.secondary)
                (Text("Privacy. ").fontWeight(.semibold).foregroundColor(.primary)
                 + Text("On a free key, Google may use your audio to improve its products. On a key with billing turned on, it doesn't. Tembr itself never receives your audio."))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: 12)).foregroundStyle(.secondary)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: 608, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.05)))
        }
    }

    private func numbered<Trailing: View>(_ n: Int, _ text: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 10) {
            Text("\(n)").font(.system(size: 11.5, weight: .semibold))
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color(nsColor: .controlColor)))
                .overlay(Circle().strokeBorder(Color(nsColor: .separatorColor)))
            Text(text).font(.system(size: 13.5)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 10)
            trailing()
        }
        .frame(maxWidth: 608)
    }

    // MARK: Step 3

    private var virtualMic: some View {
        VStack(alignment: .leading, spacing: 0) {
            title("Install the virtual microphone", "Call apps can't hear Tembr directly. Tembr sends your voice and the translation into a virtual microphone called BlackHole 2ch, and your call app listens to it.")
            VStack(alignment: .leading, spacing: 12) {
                if let mic = model.virtualMic {
                    Label {
                        Text("\(mic.name) is installed.")
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Tone.ok)
                    }
                    .font(.system(size: 14))
                } else {
                    VirtualMicButton(installer: installer).controlSize(.large)
                    Text("macOS asks for your password once. Sound on this Mac stops for a second while BlackHole starts.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .padding(.top, 22)
            Spacer(minLength: 12)
            Text("BlackHole is free, open-source software by Existential Audio. Tembr downloads it from their site and checks the file before installing it.")
                .font(.system(size: 12)).foregroundStyle(.secondary).frame(maxWidth: 560, alignment: .leading)
        }
    }

    // MARK: Step 4

    private enum TestPart { case mic, key, test }

    private var testPart: TestPart {
        if model.micStatus != .authorized { return .mic }
        if settings.talkKey.isSolo && !SoloKey.allowed { return .key }
        return .test
    }

    @ViewBuilder private var soundTest: some View {
        switch testPart {
        case .mic:
            title("Let Tembr hear you", settings.passVoice
                  ? "Tembr listens to your microphone while you hold \(TalkKeyName.long(settings.talkKey)), and during calls that use BlackHole 2ch, to pass your voice on."
                  : "Tembr listens to your microphone while you hold \(TalkKeyName.long(settings.talkKey)).")
            permissionCard(icon: "mic", name: "Microphone",
                           text: model.micStatus == .denied ? "It is turned off. Turn on Tembr under Privacy & Security, Microphone."
                                                            : "macOS will ask you to allow it.")
        case .key:
            title("Let Tembr notice \(TalkKeyName.long(settings.talkKey))", "macOS calls this Input Monitoring. Turn on Tembr in the list that opens, then come back. This window continues by itself.")
            permissionCard(icon: "keyboard", name: "Input Monitoring",
                           text: "Tembr only checks whether \(TalkKeyName.long(settings.talkKey)) is held. It never reads what you type.")
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Waiting for permission…").font(.system(size: 12.5)).foregroundStyle(.secondary)
            }
            .padding(.top, 14)
            Text("Rather not allow this? Pick a key combination such as ⌃ ⇧ Space instead. It needs no permission.")
                .font(.system(size: 12.5)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 18)
            TalkKeyRow(model: model).padding(.top, 6)
        case .test:
            if testDone || skippedTest {
                Text(testPassed ? "It works. This is what they will hear." : skippedTest && tester.result == nil ? "One last step" : "Try it with one sentence")
                    .font(.system(size: 24, weight: .semibold))
                if !skippedTest || tester.result != nil { SoundTest(model: model, tester: tester, autoStart: !rendering).padding(.top, 14) }
                lastStep.padding(.top, 12)
                DictationSetupNote(model: model, settings: model.dictation.settings).padding(.top, 14)
            } else {
                Text("Try it with one sentence").font(.system(size: 24, weight: .semibold))
                SoundTest(model: model, tester: tester, autoStart: !rendering).padding(.top, 18)
            }
        }
    }

    private var testDone: Bool { tester.phase == .done }

    private func permissionCard(icon: String, name: String, text: String) -> some View {
        HStack(spacing: 16) {
            Image(systemName: icon).font(.system(size: 18)).foregroundStyle(Tone.youText)
                .frame(width: 40, height: 40)
                .background(RoundedRectangle(cornerRadius: 10).fill(Tone.you.opacity(0.16)))
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 13.5, weight: .semibold))
                Text(text).font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: 560)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.05)))
        .padding(.top, 22)
    }

    private var lastStep: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "powerplug").font(.system(size: 17)).foregroundStyle(Tone.themText)
            VStack(alignment: .leading, spacing: 4) {
                (Text("Last step: in your call app, choose ") + Text("BlackHole 2ch").foregroundColor(Tone.themText) + Text(" as the microphone."))
                    .font(.system(size: 14, weight: .semibold))
                Text("In Zoom, Teams, Meet or another call app, open the microphone menu and pick BlackHole 2ch once, and keep it for the whole call. "
                     + (settings.passVoice
                        ? "While you hold \(TalkKeyName.short(settings.talkKey)), the call hears the translation instead of your voice; about a second after the translation ends, the call hears you again. "
                        : "While you hold \(TalkKeyName.short(settings.talkKey)), the call hears the translation, and between translations it hears silence. ")
                     + "Keep Tembr open while you talk. Tembr tells you in the menu bar when your call app has picked it.")
                    .font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: 608, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Tone.them.opacity(0.09)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Tone.them, lineWidth: 1.5))
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            if step > 1 {
                Button("Back") {
                    if tester.busy { tester.cancel() }
                    step -= 1
                }
                .buttonStyle(.borderless)
            }
            Spacer()
            if let hint { Text(hint).font(.system(size: 12)).foregroundStyle(.secondary) }
            if step == 4, testPart == .test, !testDone, !skippedTest {
                Button("Skip the test") {
                    if tester.busy { tester.cancel() }
                    skippedTest = true
                }
                .buttonStyle(.borderless)
            }
            primary
        }
        .padding(.horizontal, 24).padding(.top, 14).padding(.bottom, 20)
    }

    private var hint: String? {
        switch step {
        case 2 where !keyReady: GoogleKey.read() == nil ? "Paste your key to continue" : nil
        case 3 where model.virtualMic == nil: "Install BlackHole 2ch to continue"
        default: nil
        }
    }

    @ViewBuilder private var primary: some View {
        switch step {
        case 1, 2, 3:
            Button("Continue") { advance() }
                .disabled((step == 1 && settings.speakVoice == nil) || (step == 2 && !keyReady) || (step == 3 && model.virtualMic == nil))
                .modifier(PrimaryLarge())
        default:
            switch testPart {
            case .mic:
                Button(model.micStatus == .denied ? "Open System Settings" : "Continue") {
                    if model.micStatus == .denied {
                        model.openMicrophoneSettings()
                    } else {
                        AVCaptureDevice.requestAccess(for: .audio) { _ in
                            DispatchQueue.main.async { MainActor.assumeIsolated { model.refreshPermissions() } }
                        }
                    }
                }
                .modifier(PrimaryLarge())
            case .key:
                Button("Open System Settings") { model.allowTalkKey() }.modifier(PrimaryLarge())
            case .test:
                Button("Done") { done() }
                    .disabled(!testDone && !skippedTest)
                    .modifier(PrimaryLarge())
            }
        }
    }

    private func advance() {
        step += 1
        if step == 4, !settings.speakEnabled { model.enableSpeaking(true) }
    }

    private func done() {
        if tester.busy { tester.cancel() }
        if !settings.speakEnabled { model.enableSpeaking(true) }
        settings.speakConfirmed = true
        model.setupDone = true
        finish()
    }
}

private struct PrimaryLarge: ViewModifier {
    func body(content: Content) -> some View {
        content.buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
    }
}

// MARK: - The path strip

struct PathStrip: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: AppSettings
    let step: Int
    let testPassed: Bool

    private var micOK: Bool { model.micStatus == .authorized }
    private var keyOK: Bool { GoogleKey.read() != nil && GoogleKey.lastCheck?.check != .rejected && GoogleKey.lastCheck?.check != .region }
    private var cableOK: Bool { model.virtualMic != nil }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            node(them: false, title: "You", detail: settings.speakFromLang.name, done: step > 1, lit: step == 1 || step == 4)
            link(them: false, title: "Your microphone", solid: micOK, lit: step == 4)
            tembr
            link(them: true, title: "BlackHole 2ch", solid: cableOK, lit: step == 3)
            node(them: true, title: "Your call", detail: Languages.name(of: model.targetCode), done: step > 1, lit: step == 1 || step == 3)
        }
        .padding(.horizontal, 48).padding(.top, 4).padding(.bottom, 16)
        .background(Color.primary.opacity(0.025))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(step) of 4. You speak \(settings.speakFromLang.name); your call hears \(Languages.name(of: model.targetCode)).")
    }

    private func node(them: Bool, title: String, detail: String, done: Bool, lit: Bool) -> some View {
        VStack(spacing: 7) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: them ? "person.2" : "person")
                    .font(.system(size: 17))
                    .foregroundStyle(them ? Tone.themText : Tone.youText)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill((them ? Tone.them : Tone.you).opacity(0.15)))
                    .overlay(Circle().strokeBorder(them ? Tone.them : Tone.you, lineWidth: 1.5))
                if done { check }
            }
            VStack(spacing: 1) {
                Text(title).font(.system(size: 12, weight: .semibold))
                Text(detail).font(.system(size: 11.5)).foregroundStyle(them ? Tone.themText : Tone.youText).lineLimit(1)
            }
        }
        .frame(width: 116)
        .opacity(lit || testPassed ? 1 : 0.4)
    }

    private var tembr: some View {
        VStack(spacing: 7) {
            ZStack(alignment: .bottomTrailing) {
                BrandMark(size: 44).frame(width: 40, height: 40)
                if keyOK, step > 2 { check }
            }
            VStack(spacing: 1) {
                Text("Tembr").font(.system(size: 12, weight: .semibold))
                Text("Google key").font(.system(size: 11.5, weight: step == 2 ? .semibold : .regular))
                    .foregroundStyle(step == 2 ? .primary : .secondary)
            }
        }
        .frame(width: 116)
        .opacity(step == 2 || testPassed ? 1 : 0.4)
    }

    private func link(them: Bool, title: String, solid: Bool, lit: Bool) -> some View {
        VStack(spacing: 0) {
            Group {
                if solid {
                    Capsule().fill(them ? Tone.them : Tone.you).frame(height: 2)
                } else {
                    Line().stroke(Tone.idle, style: StrokeStyle(lineWidth: 2, dash: [5, 5])).frame(height: 2)
                }
            }
            .frame(height: 40)
            Text(title).font(.system(size: 11.5, weight: lit ? .semibold : .regular))
                .foregroundStyle(lit ? .primary : .secondary).lineLimit(1)
                .offset(y: -12)
        }
        .frame(maxWidth: .infinity)
        .opacity(lit || testPassed ? 1 : 0.4)
    }

    private var check: some View {
        Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 15))
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, Tone.ok)
            .background(Circle().fill(Color(nsColor: .windowBackgroundColor)).padding(1))
            .offset(x: 5, y: 3)
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: rect.minX, y: rect.midY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            return p
        }
    }
}

// MARK: - Sound test

struct SoundTest: View {
    @ObservedObject var model: AppModel
    @ObservedObject var tester: SpeakTester
    var autoStart = true
    @State private var holding = false

    private var held: Bool { model.speakPhase == .listening || tester.phase == .talking }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch tester.phase {
            case .done:
                if let r = tester.result { result(r) }
            case .working, .scoring:
                live(.translating, "Translating…", "Recording what the call hears, to play it back to you.")
            case .idle, .preparing:
                if autoStart { ProgressView().controlSize(.small) } else { ready }
            case .ready, .talking:
                if held {
                    HStack(spacing: 22) {
                        BigKey(key: model.settings.talkKey, pressed: true)
                        live(.listening, "Listening…", "Let go when you finish the sentence.")
                    }
                } else {
                    ready
                }
            }
        }
        .onAppear {
            if autoStart, tester.phase == .idle { tester.start(.voice) }
        }
    }

    private var ready: some View {
        HStack(alignment: .top, spacing: 22) {
            BigKey(key: model.settings.talkKey, pressed: false)
            VStack(alignment: .leading, spacing: 10) {
                (Text("Hold \(TalkKeyName.long(model.settings.talkKey)) and say something like ")
                 + Text("“Hello, can you hear me well?”").fontWeight(.semibold).foregroundColor(Tone.youText)
                 + Text(model.settings.speakFromLang.code == "en" ? ", then let go." : " in \(model.settings.speakFromLang.name), then let go."))
                    .font(.system(size: 13.5)).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 440, alignment: .leading)
                Label("Or hold here to speak", systemImage: "mic")
                    .font(.system(size: 12.5))
                    .padding(.horizontal, 12).frame(height: 28)
                    .background(Capsule().fill(Color(nsColor: .controlColor)))
                    .overlay(Capsule().strokeBorder(Color(nsColor: .separatorColor)))
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { _ in if !holding { holding = true; tester.beginTalking() } }
                        .onEnded { _ in holding = false; tester.endTalking() })
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel("Hold to speak")
                HStack(spacing: 4) {
                    Text("Can't speak now?").foregroundStyle(.secondary)
                    Button("Play a sample sentence") { tester.cancel(); tester.start(.sample) }.buttonStyle(.link)
                }
                .font(.system(size: 12.5))
                TalkKeyRow(model: model).padding(.top, 8)
            }
        }
    }

    private func live(_ mode: TMeter.Mode, _ title: String, _ detail: String) -> some View {
        HStack(spacing: 14) {
            TMeter(mode: mode)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(mode == .listening ? Tone.youText : Tone.themText)
                Text(detail).font(.system(size: 12.5)).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func result(_ r: SpeakTestResult) -> some View {
        let text = r.translation ?? (model.spokenTranslation.isEmpty ? "" : model.spokenTranslation)
        HStack(spacing: 12) {
            Button {
                tester.playing == r.heardURL ? tester.stopPlaying() : tester.play(r.heardURL)
            } label: {
                Image(systemName: tester.playing == r.heardURL ? "stop.fill" : "play.fill")
                    .font(.system(size: 12)).foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.accentColor))
            }
            .buttonStyle(.plain)
            .disabled(r.heardURL == nil)
            .accessibilityLabel("Play what the call heard")
            VStack(alignment: .leading, spacing: 2) {
                Text(text.isEmpty ? "Nothing came through yet" : text).font(.system(size: 14, weight: .medium))
                    .lineLimit(2)
                Text(r.broken == nil ? latency(r) : (r.problem ?? "The sentence didn't reach the call."))
                    .font(.system(size: 12)).foregroundStyle(r.broken == nil ? Color.secondary : Tone.alert)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Try again") { tester.start(.voice) }.buttonStyle(.borderless)
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .frame(maxWidth: 608)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
    }

    private func latency(_ r: SpeakTestResult) -> String {
        guard let v = r.firstHeard else { return "This is the recording of what went into BlackHole 2ch." }
        if v <= 0.1 { return "They started hearing the translation while you were still speaking." }
        return String(format: "They heard the first words %.1f seconds after you let go.", v)
    }

}

import AppKit
import Carbon.HIToolbox
import SwiftUI

// MARK: - Settings window

struct TembrSettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: AppSettings
    @ObservedObject var installer: VirtualMicInstaller
    @ObservedObject var vocabulary: Vocabulary
    @ObservedObject var loginItem: LoginItem
    @State private var replacingKey = false
    @State private var newWord = ""

    private static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""

    static let microphonesID = "microphones"

    var body: some View {
        ScrollViewReader { proxy in
            form
                .onAppear { scroll(proxy) }
                .onChange(of: model.settingsScroll) { _, _ in scroll(proxy) }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        guard let id = model.settingsScroll else { return }
        model.settingsScroll = nil
        DispatchQueue.main.async { proxy.scrollTo(id, anchor: .top) }
    }

    private var form: some View {
        Form {
            languages
            subtitles
            googleKey
            microphones.id(Self.microphonesID)
            words
            transcripts
            key
            DictationSection(dictation: model.dictation, settings: model.dictation.settings) { HoldKeyField(model: model, role: .dictation) }
            privacy
            general
        }
        .formStyle(.grouped)
        .frame(width: 640)
        .frame(minHeight: 480, idealHeight: 760)
        .sheet(item: $model.callGuide) { guide in
            CallGuideSheet(model: model, guide: guide) { model.callGuide = nil }
        }
        .sheet(isPresented: $model.soundTestShown, onDismiss: { model.speakTester.discardRecordings() }) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Test your voice").font(.system(size: 17, weight: .semibold))
                SoundTest(model: model, tester: model.speakTester)
                HStack {
                    Spacer()
                    Button("Done") {
                        if model.speakTester.busy { model.speakTester.cancel() }
                        model.soundTestShown = false
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(24)
            .frame(width: 560)
        }
        .onAppear { loginItem.refresh() }
    }

    // MARK: Languages

    private var languages: some View {
        Section("Languages") {
            Picker(selection: Binding(get: { settings.speakFrom }, set: { locale in
                if let l = speakLanguages.first(where: { $0.locale == locale }) { model.pickSpeak(l) }
            })) {
                ForEach(Languages.speak, id: \.locale) { Text($0.menuTitle).tag($0.locale) }
            } label: {
                HStack(spacing: 8) { SideDot(them: false); Text("I speak") }
            }
            Picker(selection: Binding(get: { model.targetCode }, set: { code in
                if let l = targetLanguages.first(where: { $0.code == code }) { model.pickHear(l) }
            })) {
                ForEach(Languages.hear(except: settings.speakFromLang), id: \.code) { Text($0.menuTitle).tag($0.code) }
            } label: {
                HStack(spacing: 8) { SideDot(them: true); Text("They hear") }
            }
            Picker(selection: $settings.speakVoice) {
                if settings.speakVoice == nil { Text("Choose…").tag(SpeakVoice?.none) }
                ForEach(SpeakVoice.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
            } label: {
                Label {
                    Text("Voice")
                    Text("A voice like yours copies how you sound, but it can change between sentences.")
                } icon: {
                    SideDot(them: true)
                }
            }
        }
    }

    // MARK: Subtitles

    private var subtitles: some View {
        Section {
            SubtitleRow(model: model, settings: settings, inSettings: true)
            if let ears = settings.subtitlesBy {
                Picker(selection: Binding(get: { ears }, set: { model.changeEars($0) })) {
                    Text("Google").tag(SubtitleEars.google)
                    Text("This Mac").tag(SubtitleEars.mac)
                } label: {
                    Text("Who listens")
                    Text(ears == .google ? "All \(speakLanguages.count) languages, most accurate. Tell the other side before you turn subtitles on."
                         : "Nothing leaves this Mac. Less accurate, in fewer languages.")
                }
            }
        } header: {
            Text("Subtitles")
        }
    }

    // MARK: Google key

    private var googleKey: some View {
        Section {
            if GoogleKey.read() == nil || replacingKey {
                VStack(alignment: .leading, spacing: 6) {
                    Text(replacingKey ? "Paste the new key" : "Google key")
                    GoogleKeyEntry(model: model) { replacingKey = false }
                }
                .padding(.vertical, 2)
            } else {
                LabeledContent {
                    HStack(spacing: 8) {
                        Button("Check again") { recheck() }
                        Button("Replace…") { replacingKey = true }
                        Button("Remove") {
                            AIKey.remove(LiveInterpreter.service)
                            GoogleKey.forget()
                            model.listen.keyChanged()
                            model.objectWillChange.send()
                        }
                    }
                } label: {
                    Text("Google key")
                    Text(keyStatus)
                }
            }
        } header: {
            Text("Google key")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Note("On a free key, Google may use the audio it gets to improve its products. On a key with billing turned on, it doesn't. [Open Google AI Studio](https://aistudio.google.com/apikey)")
                Note("Let the key use only the Gemini API: on the API Keys page of Google AI Studio, a key marked Unrestricted can be set to Restrict to Gemini API only. In the Google Cloud console, the same is APIs & Services › Credentials › your key › API restrictions › Generative Language API. With billing on, set a budget alert in Billing › Budgets & alerts.")
            }
        }
    }

    private var keyStatus: String {
        guard let last = GoogleKey.lastCheck else { return "Saved on this Mac." }
        let time = last.at.formatted(date: .omitted, time: .shortened)
        let day = Calendar.current.isDateInToday(last.at) ? "today at \(time)" : last.at.formatted(date: .abbreviated, time: .shortened)
        return "Saved on this Mac. Checked \(day): \(last.check.message)"
    }

    private func recheck() {
        guard let key = GoogleKey.read() else { return }
        Task {
            let r = await GoogleKey.check(key)
            GoogleKey.remember(r)
            model.objectWillChange.send()
        }
    }

    // MARK: Microphones

    private var microphones: some View {
        Section {
            Picker(selection: $settings.speakMic) {
                Text(autoMicTitle).tag("")
                ForEach(model.systemMic.realInputs, id: \.uid) { Text($0.name).tag($0.uid) }
            } label: {
                Label {
                    Text("Your microphone")
                    Text(settings.passVoice
                         ? "Tembr hears you through it while you hold \(TalkKeyName.short(settings.talkKey)), and passes your voice on to calls that use BlackHole 2ch."
                         : "Tembr hears you through it while you hold \(TalkKeyName.short(settings.talkKey)).")
                } icon: {
                    Image(systemName: "mic").foregroundStyle(Tone.youText)
                }
            }
            Toggle(isOn: $settings.passVoice) {
                Label {
                    Text("Pass my voice to the call")
                    Text(settings.passVoice ? "Between translations, the call hears your own voice through BlackHole 2ch."
                         : "Off: between translations, the call hears silence.")
                } icon: {
                    Image(systemName: "waveform").foregroundStyle(Tone.youText)
                }
            }
            LabeledContent {
                if model.virtualMic != nil {
                    Button("Test sound…") { model.soundTestShown = true }
                } else {
                    VirtualMicButton(installer: installer)
                }
            } label: {
                Label {
                    Text("Virtual microphone")
                    Text(model.virtualMic.map { "\($0.name) is installed. Your call app hears Tembr through it." }
                         ?? "Not installed. Your call app needs it to hear the translation.")
                } icon: {
                    Image(systemName: "powerplug").foregroundStyle(Tone.themText)
                }
            }
            ForEach(model.callUsers.filter { $0.state != .idle }) { user in
                LabeledContent {
                    if user.state == .virtualMic {
                        Label("Hears Tembr", systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
                            .labelStyle(.titleAndIcon).symbolRenderingMode(.multicolor)
                    } else {
                        Button("Show me how") {
                            var mic = ""
                            if case .otherMic(let name) = user.state { mic = name }
                            model.callGuide = CallGuide(name: user.name, bundleID: user.bundleID, mic: mic)
                        }
                    }
                } label: {
                    Text(user.name)
                    Text(usage(user))
                }
            }
        } header: {
            Text("Microphones")
        } footer: {
            Note("Call apps show up here while they use a microphone, and most other apps while they use BlackHole 2ch.")
        }
    }

    private var autoMicTitle: String {
        AudioDevices.defaultInput.map { "Same as macOS (\($0.name))" } ?? "Same as macOS"
    }

    private func usage(_ user: MicUser) -> String {
        switch user.state {
        case .virtualMic where CallApps.isRecorder(user.bundleID):
            model.forwardingTo != nil ? "Uses BlackHole 2ch. It hears your voice too while your call does."
                : "Uses BlackHole 2ch. Tembr doesn't open your microphone for it."
        case .virtualMic: model.forwardingTo != nil ? "Uses BlackHole 2ch. It hears your own voice between translations." : "Uses BlackHole 2ch"
        case .otherMic(let mic): mic.isEmpty ? "Uses another microphone, so the other side can't hear Tembr." : "Uses \(mic), so the other side can't hear Tembr."
        case .idle: ""
        }
    }

    // MARK: Words

    private var words: some View {
        Section {
            HStack(spacing: 8) {
                TextField("Add a name or term", text: $newWord)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addWord)
                Button("Add", action: addWord).disabled(newWord.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if !vocabulary.terms.isEmpty {
                WordChips(words: vocabulary.terms.map(\.word)) { vocabulary.remove($0) }
            }
        } header: {
            Text("Words")
        } footer: {
            Note("Names, products and terms you use in calls. Google hears them more accurately when they are here.")
        }
    }

    private func addWord() {
        let word = newWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else { return }
        _ = vocabulary.importText(word)
        newWord = ""
        model.speakFromChanged()
    }

    // MARK: Transcripts

    private var transcripts: some View {
        Section {
            LabeledContent {
                TranscriptFolderMenu(model: model, exporter: model.folderExport)
            } label: {
                Text("Save transcripts to")
                Text(model.transcriptFolder.map { "Each call with subtitles is saved in \($0.lastPathComponent) as a text file." }
                     ?? (settings.recordAudio ? "Kept on this Mac with each call's recording."
                         : "Not saved: when subtitles stop, Tembr removes the call's text from this Mac."))
            }
            if let problem = model.folderExport.problem {
                Label(problemText(problem), systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Tone.alert).font(.system(size: 12.5))
            }
        } header: {
            Text("Transcripts")
        } footer: {
            Note("Make one folder per project and choose it before a call. Each transcript has both sides of the call and the translation. Find, open and delete them in Finder.")
        }
    }

    private func problemText(_ p: FolderExporter.Problem) -> String {
        switch p {
        case .denied: "Tembr may not write to this folder. Choose another folder, or allow access in System Settings, Privacy & Security, Files and Folders."
        case .missing: "This folder no longer exists. Choose another folder."
        case .failed(let why): "Couldn't save the transcript: \(why)"
        }
    }

    // MARK: Key

    private var key: some View {
        Section("Key") {
            LabeledContent {
                HoldKeyField(model: model)
            } label: {
                Text("Hold to speak")
                Text("Hold it while you speak, let go when you finish.")
            }
        }
    }

    // MARK: Privacy

    private var privacy: some View {
        Section {
            Toggle(isOn: $settings.recordAudio) {
                Text("Record meeting audio")
                Text(settings.recordAudio ? "On from the next call: while subtitles are on, the sound and text of the call are saved on this Mac."
                     : "Off: Tembr keeps no sound from your calls.")
            }
            if settings.recordAudio {
                LabeledContent("Recordings") {
                    Button("Show in Finder") { NSWorkspace.shared.open(model.store.root) }
                }
            }
        } header: {
            Text("Privacy")
        } footer: {
            Note("While you hold \(TalkKeyName.short(settings.talkKey)), your voice goes from this Mac to Google for translation. \(forwardPrivacy)\(subtitlePrivacy) Tembr has no server that receives either.")
        }
    }

    private var forwardPrivacy: String {
        settings.passVoice ? "During a call, when you don't hold it, your voice goes only to the apps that use BlackHole 2ch as their microphone, such as your call app. " : ""
    }

    private var subtitlePrivacy: String {
        settings.subtitlesBy == .mac ? "With subtitles on, the sound of the call and its text stay on this Mac."
            : "With subtitles on, the sound this Mac plays goes to Google too."
    }

    // MARK: General

    private var general: some View {
        Section {
            Toggle("Open Tembr at login", isOn: Binding(get: { loginItem.enabled }, set: { loginItem.set($0) }))
            LabeledContent {
                Button("Run setup again…") { model.openOnboarding?() }
            } label: {
                Text("Setup")
                Text("Go through languages, key, virtual microphone and the sound test again.")
            }
        } header: {
            Text("General")
        } footer: {
            Text("Tembr \(Self.version)").font(.system(size: 11.5)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center).padding(.top, 6)
        }
    }
}

private struct Note: View {
    let text: LocalizedStringKey
    init(_ text: String) { self.text = LocalizedStringKey(text) }
    var body: some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Pieces shared with the first run

struct GoogleKeyEntry: View {
    @ObservedObject var model: AppModel
    var onWorks: () -> Void = {}
    @State private var draft = ""
    @State private var checking = false
    @State private var result: GoogleKey.Check?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SecureField("Paste your key", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 380)
                    .onSubmit(save)
                    .onChange(of: draft) { old, new in
                        if old.isEmpty, GoogleKey.looksLikeKey(new) { save() }
                    }
                Button("Save", action: save)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || checking)
            }
            if checking {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Checking the key with Google…")
                }
                .font(.system(size: 12.5)).foregroundStyle(.secondary)
            } else if let result {
                Label {
                    Text(result.message).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: result == .works ? "checkmark.circle.fill" : result == .offline ? "wifi.exclamationmark" : "exclamationmark.triangle.fill")
                        .foregroundStyle(result == .works ? Tone.ok : result == .offline ? Color.secondary : Tone.alert)
                }
                .font(.system(size: 12.5))
            }
        }
    }

    private func save() {
        let key = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !checking, AIKey.save(key, LiveInterpreter.service) else { return }
        draft = ""
        model.speakFromChanged()
        checking = true
        result = nil
        Task {
            let r = await GoogleKey.check(key)
            checking = false
            result = r
            GoogleKey.remember(r)
            model.objectWillChange.send()
            model.listen.keyChanged()
            if r == .works || r == .offline { onWorks() }
        }
    }
}

struct VirtualMicButton: View {
    @ObservedObject var installer: VirtualMicInstaller

    var body: some View {
        switch installer.state {
        case .downloading: progress("Downloading BlackHole 2ch…")
        case .installing: progress("Installing… enter your password in the macOS window.")
        case .reloading: progress("Starting BlackHole 2ch…")
        case .testing: progress("Checking BlackHole 2ch…")
        case .failed(let why):
            VStack(alignment: .leading, spacing: 6) {
                Label(why, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Tone.alert).font(.system(size: 12.5))
                Button("Try again") { installer.next() }
            }
        case .idle:
            Button(installer.isOnDisk ? "Start BlackHole 2ch" : "Install BlackHole 2ch") { installer.next() }
        }
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).font(.system(size: 12.5)).foregroundStyle(.secondary)
        }
    }
}

struct WordChips: View {
    let words: [String]
    let remove: (String) -> Void

    var body: some View {
        FlowRows(spacing: 6) {
            ForEach(words, id: \.self) { word in
                HStack(spacing: 4) {
                    Text(word).font(.system(size: 12.5))
                    Button { remove(word) } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove \(word)")
                }
                .padding(.leading, 9).padding(.trailing, 7).padding(.vertical, 4)
                .background(Capsule().fill(Color(nsColor: .controlColor)))
                .overlay(Capsule().strokeBorder(Color(nsColor: .separatorColor)))
            }
        }
    }
}

struct FlowRows: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 520
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += row + spacing; row = 0 }
            x += size.width + spacing
            row = max(row, size.height)
        }
        return CGSize(width: width, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += row + spacing; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}

// MARK: - Hold-to-speak key

struct HoldKeyField: View {
    @ObservedObject var model: AppModel
    var role: AppModel.ShortcutRole = .talk
    var alignment: HorizontalAlignment = .trailing
    @State private var recording = false
    @State private var error: String?
    @State private var monitor: Any?
    @State private var solo: Int?

    var body: some View {
        VStack(alignment: alignment, spacing: 4) {
            HStack(spacing: 8) {
                if recording {
                    Text("Press a key…")
                        .font(.system(size: 12.5)).foregroundStyle(.secondary)
                        .padding(.horizontal, 10).frame(height: 24)
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 1.5))
                    Button("Cancel") { stop() }
                } else {
                    KeyHint(text: current.display)
                    if role == .talk && !current.isRightOption {
                        Button("Use right ⌥") { error = model.setShortcut(.rightOption, for: .talk) }
                    }
                    Button("Change…") { start() }
                }
            }
            if let error {
                Text(error).font(.system(size: 11.5)).foregroundStyle(Tone.alert)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 360, alignment: .leading)
            } else if current == Shortcut(keyCode: kVK_Function, modifiers: 0) && FnKey.hasSystemAction {
                Text("If fn opens emoji or switches the input source, set “Press 🌐 key to” to “Do Nothing” in System Settings › Keyboard.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 360, alignment: .leading)
                Button("Open Keyboard Settings") { model.openDictationSettings() }
                    .buttonStyle(.link).font(.system(size: 11.5))
            }
        }
        .onDisappear { stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in stop() }
    }

    private var current: Shortcut { role == .dictation ? model.dictation.settings.key : model.settings.talkKey }

    private func start() {
        error = nil
        recording = true
        solo = nil
        model.suspendShortcuts(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { e in
            handle(e)
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard recording else { return }
        recording = false
        model.suspendShortcuts(false)
    }

    private func handle(_ e: NSEvent) {
        let flags = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch e.type {
        case .keyDown:
            if e.keyCode == UInt16(kVK_Escape) && flags.isEmpty { stop(); return }
            commit(Shortcut(keyCode: e.keyCode, flags: flags))
        case .flagsChanged:
            let code = Int(e.keyCode)
            guard let bit = Shortcut.modifierBits[code] else { solo = nil; return }
            let raw = UInt64(e.modifierFlags.rawValue)
            if raw & bit != 0 {
                solo = raw & (Shortcut.modifierMask & ~bit) == 0 ? code : nil
            } else if solo == code {
                commit(Shortcut(keyCode: code, modifiers: 0))
            }
        default:
            break
        }
    }

    private func commit(_ s: Shortcut) {
        error = model.setShortcut(s, for: role)
        stop()
    }
}

struct TalkKeyRow: View {
    @ObservedObject var model: AppModel
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("Talk key").font(.system(size: 12.5)).foregroundStyle(.secondary)
            HoldKeyField(model: model, alignment: .leading)
        }
    }
}

// MARK: - Call app guide

struct CallGuideSheet: View {
    @ObservedObject var model: AppModel
    let guide: CallGuide
    let close: () -> Void

    private var steps: [String] {
        switch guide.bundleID {
        case "us.zoom.xos":
            ["In the meeting, click the arrow next to the microphone button.",
             "Under Select a microphone, click BlackHole 2ch.",
             "If the translation sounds unclear, turn off automatic microphone volume and set background noise suppression to Low in Zoom's audio settings. This also changes how your own voice sounds."]
        case _ where CallApps.browsers.contains(guide.bundleID):
            ["In the meeting page, open the audio settings.",
             "Choose BlackHole 2ch as the microphone."]
        default:
            ["In \(guide.name), open the audio or device settings.",
             "Choose BlackHole 2ch as the microphone.",
             "If the translation sounds unclear, turn noise suppression down there. This also changes how your own voice sounds."]
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Choose BlackHole 2ch in \(guide.name)").font(.system(size: 15, weight: .semibold))
            Text((guide.mic.isEmpty ? "\(guide.name) is using another microphone, so the other side never hears the translation."
                  : "\(guide.name) is using \(guide.mic), so the other side never hears the translation.")
                 + (model.settings.passVoice
                    ? " Choose BlackHole 2ch once and keep it: while you hold the key, they hear the translation instead of your voice, and about a second after it ends they hear you again."
                    : " Choose BlackHole 2ch once and keep it: they hear the translation when you hold the key, and silence between translations."))
                .font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 9) {
                ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Text("\(i + 1)").font(.system(size: 11.5, weight: .semibold))
                            .frame(width: 20, height: 20)
                            .background(Circle().fill(Color(nsColor: .controlColor)))
                        Text(step).font(.system(size: 13)).foregroundStyle(i == 2 ? .secondary : .primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Not now", action: close).keyboardShortcut(.cancelAction)
                Button("Open \(guide.name)") { model.openApp(guide.bundleID) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 460)
        .onChange(of: model.micUsers) { _, users in
            if users.contains(where: { $0.bundleID == guide.bundleID && $0.state == .virtualMic }) { close() }
        }
    }
}

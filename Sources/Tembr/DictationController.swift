import AppKit
import AVFoundation
import Carbon.HIToolbox
import CoreAudio

// MARK: - What stops dictation

enum DictationIssue: Equatable {
    case noKey, micDenied, accessibility, keyPermission, keyTaken

    var title: String {
        switch self {
        case .noKey: "Add your Google key"
        case .micDenied: "Tembr can't use your microphone"
        case .accessibility: "Let Tembr type for you"
        case .keyPermission: "The dictation key needs permission"
        case .keyTaken: "Another app uses the dictation key"
        }
    }

    var detail: String {
        switch self {
        case .noKey: "Google writes down what you say. Add the key in Settings."
        case .micDenied: "Allow it in System Settings, under Privacy & Security, Microphone."
        case .accessibility: "Turn on Tembr under Privacy & Security, \(PermissionPane.accessibility). Until then, the text is copied for you to paste."
        case .keyPermission: "Turn on Tembr under Privacy & Security, Input Monitoring."
        case .keyTaken: "Pick another key for dictation in Settings."
        }
    }

    var fix: String {
        switch self {
        case .noKey: "Add key"
        case .keyTaken: "Open Settings"
        case .micDenied, .accessibility, .keyPermission: "Open System Settings"
        }
    }
}

// MARK: - Dictation

@MainActor
final class Dictation: ObservableObject {
    enum Phase: Equatable { case idle, listening, writing, translating }

    static let tail = 0.12
    static let cueDelay = 0.2
    static let silentAfter = 6.0
    static let answerLimit = 8.0
    static let quietLevel: Float = 0.003

    let settings: DictationSettings
    let level = DictationLevel()
    lazy var indicator = DictationIndicator(level: level)
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var trusted = AXIsProcessTrusted()
    @Published private(set) var keyNeedsPermission = false
    @Published private(set) var keyTaken = false
    @Published private(set) var micDenied = false
    @Published private(set) var lastText: String?
    @Published private(set) var canRetry = false

    var googleKey: () -> String? = { nil }
    var terms: () -> [String] = { [] }
    var inputDevice: () -> OutputDevice? = { nil }
    var talking: () -> Bool = { false }
    var talkKey: () -> Shortcut = { .defaultTalk }
    var openSettings: () -> Void = {}
    var closePanel: () -> Void = {}
    var holdChanged: (Bool) -> Void = { _ in }

    private let combo = HotKey(id: 3, shortcut: DictationKeys.preferred[1])
    private let solo = SoloKey()
    private var press = DictationPress()
    private let mic = DictationMic()
    private let heard = DictationTake()
    private var session: DictationSession?
    private var sessionID = 0
    private var transcript = DictationTranscript(mode: .smart)
    private var escapes: [Any] = []
    private var poll: Timer?
    private var watch: Timer?
    private var answerTimer: DispatchWorkItem?
    private var suspended = false
    private var holdingMic = false
    private var pressedAt = Date()
    private var releasedAt: Date?
    private var readyAt: Date?
    private var cued = false
    private var warned = false
    private var retryAudio: Data?
    private var targetApp: NSRunningApplication?
    lazy var inserter = TextInserter(focus: SystemFocus(), board: SystemPasteboard())

    init(settings: DictationSettings) {
        self.settings = settings
        let down: () -> Void = { [weak self] in DispatchQueue.main.async { MainActor.assumeIsolated { self?.keyDown() } } }
        let up: () -> Void = { [weak self] in DispatchQueue.main.async { MainActor.assumeIsolated { self?.keyUp() } } }
        combo.onDown = down
        combo.onUp = up
        solo.onDown = down
        solo.onUp = up
        solo.onCancel = { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.cancelled(byEscape: self.solo.cancelKey == kVK_Escape)
                }
            }
        }
    }

    var holding: Bool { press.holding }
    var armed: Bool { settings.enabled && !suspended && (combo.isRegistered || solo.isRunning) }

    var issue: DictationIssue? {
        guard settings.enabled else { return nil }
        if googleKey() == nil { return .noKey }
        if micDenied { return .micDenied }
        if !trusted { return .accessibility }
        if keyNeedsPermission { return .keyPermission }
        if keyTaken { return .keyTaken }
        return nil
    }

    func fix(_ issue: DictationIssue) {
        switch issue {
        case .noKey, .keyTaken: openSettings()
        case .micDenied:
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") { NSWorkspace.shared.open(url) }
        case .accessibility:
            SystemFocus.ask()
            SystemFocus.openSystemSettings()
        case .keyPermission:
            SoloKey.requestAccess()
            SoloKey.openSystemSettings()
        }
        watchPermissions()
    }

    // MARK: Turning it on

    func setEnabled(_ on: Bool) {
        settings.enabled = on
        if on {
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.refresh() } }
                }
            }
        } else {
            if press.holding { cancelled(byEscape: false) }
            lastText = nil
            retryAudio = nil
            canRetry = false
        }
        debugLog("dictation: \(on ? "on" : "off"), key \(settings.key.display)")
        apply()
    }

    func apply() {
        combo.unregister()
        solo.stop()
        var needs = false
        var taken = false
        if settings.enabled && !suspended {
            if settings.key.isSolo {
                solo.keyCode = settings.key.keyCode
                needs = !solo.start()
            } else if !combo.register(settings.key) {
                taken = true
                debugLog("dictation: \(settings.key.display) could not be registered")
            }
        }
        if keyNeedsPermission != needs { keyNeedsPermission = needs }
        if keyTaken != taken { keyTaken = taken }
        refresh()
        watchPermissions()
    }

    func suspend(_ on: Bool) {
        guard suspended != on else { return }
        suspended = on
        apply()
    }

    func refresh() {
        let t = AXIsProcessTrusted()
        if t != trusted { trusted = t }
        let denied = [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .audio))
        if denied != micDenied { micDenied = denied }
    }

    private func watchPermissions() {
        let waiting = settings.enabled && (!AXIsProcessTrusted() || keyNeedsPermission)
        guard waiting else {
            poll?.invalidate()
            poll = nil
            return
        }
        guard poll == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.keyNeedsPermission, SoloKey.allowed { self.apply() }
                self.refresh()
                if !self.settings.enabled || (self.trusted && !self.keyNeedsPermission) {
                    self.poll?.invalidate()
                    self.poll = nil
                }
            }
        }
        poll = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    // MARK: The key

    func setKey(_ key: Shortcut) -> String? {
        if let refusal = DictationKeys.refusal(key, talk: talkKey()) { return refusal }
        if key.isSystemShortcut { return "\(key.display) is a macOS shortcut. Pick another key." }
        if !key.isSolo && key != settings.key {
            let probe = HotKey(id: 9, shortcut: key)
            let free = probe.register()
            probe.unregister()
            if !free { return "Another app already uses \(key.display). Pick another key." }
        }
        settings.key = key
        if key.isSolo && settings.enabled && !SoloKey.allowed { SoloKey.requestAccess() }
        apply()
        return nil
    }

    func talkKeyChanged(to talk: Shortcut) {
        guard settings.key == talk else { return }
        settings.key = DictationKeys.fallback(avoiding: talk)
        apply()
    }

    private func keyDown() {
        guard press.down(at: Date(), enabled: settings.enabled, talking: talking()) == .open else { return }
        guard let key = googleKey() else {
            press = DictationPress()
            indicator.show(.notice("Add your Google key in Tembr Settings to dictate.", problem: true), for: 4)
            return
        }
        refresh()
        if micDenied {
            press = DictationPress()
            indicator.show(.notice("Tembr can't use your microphone. Allow it in System Settings, Privacy & Security, Microphone.", problem: true), for: 5)
            return
        }
        begin(key: key)
    }

    private func microphone() -> OutputDevice? {
        DictationMicChoice.pick(chosen: inputDevice(), inputs: AudioDevices.inputs()) {
            AudioDevices.transport($0.id) == kAudioDeviceTransportTypeBuiltIn
        }
    }

    private func begin(key: String) {
        let setup = settings.setup(terms: terms())
        transcript = DictationTranscript(mode: setup.mode)
        pressedAt = Date()
        readyAt = nil
        releasedAt = nil
        cued = false
        warned = false
        heard.reset()
        targetApp = NSWorkspace.shared.frontmostApplication
        guard let device = microphone() else {
            press = DictationPress()
            indicator.show(.notice("No microphone found. Connect one and try again.", problem: true), for: 4)
            return
        }
        sessionID += 1
        let id = sessionID
        let current = DictationSession(auth: .key(key), setup: setup) { [weak self] event in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.take(event, id: id) } }
        }
        session = current
        let level = self.level, heard = self.heard
        level.reset()
        guard mic.start(device: device, onAudio: { pcm, rms in
            current.append(pcm)
            heard.add(pcm)
            level.push(rms)
        }) else {
            current.cancel()
            session = nil
            press = DictationPress()
            indicator.show(.notice("Tembr couldn't open \(device.name). Check it in System Settings, Sound.", problem: true), for: 5)
            return
        }
        holdingMic = true
        holdChanged(true)
        if !settings.writeIn.isEmpty { DictationTranslation.warm(key: key) }
        phase = .listening
        armEscape()
        startWatch()
        debugLog("dictation: listening (\(setup.mode.rawValue), languages \(setup.languages.isEmpty ? "auto" : setup.languages.joined(separator: ",")), \(setup.terms.count) words, mic \(device.name))")
    }

    private func startWatch() {
        watch?.invalidate()
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        watch = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func tick() {
        guard press.holding else { return }
        let held = Date().timeIntervalSince(pressedAt)
        if press.tooLong(at: Date()) { keyUp(); return }
        guard held >= Self.cueDelay else { return }
        let flowing = heard.count > 0
        if !cued && flowing {
            cued = true
            indicator.show(.listening(settings.writeInName.map { "Types in \($0)" }))
            if settings.sounds { DictationSound.start.play() }
            debugLog(String(format: "dictation: sound flows %.2f s after the press", held))
        } else if !cued && indicator.state.shown != .starting {
            indicator.show(.starting)
        }
        if !warned && held >= Self.silentAfter && level.peak < Self.quietLevel {
            warned = true
            indicator.show(.silent)
            debugLog("dictation: no sound from the microphone after \(Int(Self.silentAfter)) s")
        }
    }

    private func keyUp() {
        switch press.up(at: Date()) {
        case .quietCancel:
            stopHold()
            session?.cancel()
            session = nil
            heard.reset()
            phase = .idle
            if TapHint.take() {
                indicator.show(.notice("Hold the key while you speak, then let go.", problem: false), for: 2.5)
            } else {
                indicator.hide()
            }
            debugLog("dictation: short tap, nothing sent")
        case .finish:
            stopWatch()
            disarmEscape()
            if cued && settings.sounds { DictationSound.stop.play() }
            phase = .writing
            indicator.show(.writing(nil))
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.tail) { [weak self] in
                MainActor.assumeIsolated { self?.release() }
            }
        default:
            break
        }
    }

    private func release() {
        stopMic()
        guard let current = session else { return }
        releasedAt = Date()
        current.finish()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.session === current else { return }
                self.conclude(problem: "no answer")
            }
        }
        answerTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.answerLimit, execute: work)
    }

    private func cancelled(byEscape: Bool) {
        guard press.escape() == .cancel else { return }
        let wasCued = cued
        stopHold()
        session?.cancel()
        session = nil
        heard.reset()
        phase = .idle
        if byEscape && wasCued {
            indicator.show(.notice("Stopped. Nothing was typed.", problem: false), for: 1.5)
        } else {
            indicator.hide()
        }
        debugLog("dictation: cancelled while holding (\(byEscape ? "esc" : "another key"))")
    }

    private func stopHold() {
        stopWatch()
        disarmEscape()
        stopMic()
    }

    private func stopWatch() {
        watch?.invalidate()
        watch = nil
    }

    private func stopMic() {
        mic.stop()
        guard holdingMic else { return }
        holdingMic = false
        holdChanged(false)
    }

    private func armEscape() {
        guard !settings.key.isSolo, escapes.isEmpty else { return }
        let escape = UInt16(kVK_Escape)
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            guard e.keyCode == escape else { return }
            MainActor.assumeIsolated { self?.cancelled(byEscape: true) }
        }) { escapes.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            guard e.keyCode == escape else { return e }
            MainActor.assumeIsolated { self?.cancelled(byEscape: true) }
            return nil
        }) { escapes.append(local) }
    }

    private func disarmEscape() {
        escapes.forEach(NSEvent.removeMonitor)
        escapes = []
    }

    // MARK: Google's answer

    private func take(_ event: DictationSession.Event, id: Int) {
        guard session != nil, id == sessionID else { return }
        switch event {
        case .wire(let w):
            if w == .ready, readyAt == nil {
                readyAt = Date()
                debugLog(String(format: "dictation: Google ready %.2f s after the press", Date().timeIntervalSince(pressedAt)))
            }
            let had = transcript.complete
            transcript.take(w)
            guard releasedAt != nil, transcript.complete else { return }
            if !transcript.text.isEmpty {
                conclude(problem: nil)
            } else if !had {
                DispatchQueue.main.asyncAfter(deadline: .now() + DictationRun.grace) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.session != nil, self.sessionID == id else { return }
                        self.conclude(problem: nil)
                    }
                }
            }
        case .closed(let why):
            debugLog("dictation: Google closed: \(why)")
            if press.holding {
                _ = press.escape()
                stopHold()
                session = nil
                keepForRetry()
                phase = .idle
                return
            }
            conclude(problem: why)
        }
    }

    private func keepForRetry() {
        let audio = heard.audio
        heard.reset()
        retryAudio = audio.isEmpty ? nil : audio
        canRetry = retryAudio != nil
        indicator.show(.notice(canRetry ? "Couldn't reach Google. Your words are kept: open Tembr in the menu bar and choose Try again."
                               : "Couldn't reach Google. Check the internet connection and try again.", problem: true), for: 6)
    }

    private func conclude(problem: String?) {
        answerTimer?.cancel()
        answerTimer = nil
        session?.cancel()
        session = nil
        let text = transcript.text
        let wait = releasedAt.map { Date().timeIntervalSince($0) } ?? 0
        debugLog(String(format: "dictation: text %.2f s after release, %d chars, language %@%@", wait, text.count,
                        transcript.language ?? "-", problem.map { ", problem: \($0)" } ?? ""))
        guard !text.isEmpty else {
            if problem != nil {
                keepForRetry()
            } else {
                heard.reset()
                indicator.show(.notice("Didn't hear anything. Hold the key, speak, then let go.", problem: false), for: 2.5)
            }
            done()
            return
        }
        heard.reset()
        retryAudio = nil
        canRetry = false
        guard let target = translationTarget, let key = googleKey() else {
            put(text, untranslated: false)
            return
        }
        phase = .translating
        indicator.show(.writing(Languages.name(of: target)))
        let started = Date()
        Task { [weak self] in
            let translated = await DictationTranslation.translate(text, to: target, key: key)
            guard let self else { return }
            debugLog(String(format: "dictation: translated in %.2f s, ok %@", Date().timeIntervalSince(started), translated == nil ? "no" : "yes"))
            self.put(translated ?? text, untranslated: translated == nil)
        }
    }

    private var translationTarget: String? {
        let target = settings.writeIn
        guard !target.isEmpty else { return nil }
        let spoken = settings.language.isEmpty ? transcript.language.map(LiveInterpreter.appCode)
            : speakLanguages.first { $0.locale == settings.language }?.code
        return spoken == target ? nil : target
    }

    private func put(_ text: String, untranslated: Bool) {
        lastText = text
        inserter.insert(text) { [weak self] outcome in
            self?.inserted(outcome, untranslated: untranslated)
        }
    }

    private func inserted(_ outcome: TextInserter.Outcome, untranslated: Bool) {
        switch outcome {
        case .typed, .pasted:
            if untranslated {
                indicator.show(.notice("Couldn't translate it, so it is in the language you spoke.", problem: true), for: 4)
            } else {
                indicator.show(.done, for: 0.7)
            }
        case .copied(let reason):
            indicator.show(.notice(Self.copiedMessage(reason), problem: reason == .noPermission), for: 5)
        case .refused:
            indicator.show(.notice("Not typed: this is a password field.", problem: true), for: 4)
        case .failed:
            indicator.show(.notice("Couldn't type it here. Use Paste last dictation in the Tembr menu.", problem: true), for: 4)
        }
        debugLog("dictation: \(outcome)")
        done()
    }

    static func copiedMessage(_ reason: InsertPlan.KeepReason) -> String {
        switch reason {
        case .noPermission: "Copied: press ⌘V to paste it. To type it for you, allow Tembr in \(PermissionPane.accessibility)."
        case .nothingFocused, .notText: "Copied: click where it goes and press ⌘V."
        }
    }

    private func done() {
        press.written()
        phase = .idle
        refresh()
    }

    // MARK: Safety nets

    func pasteLast() {
        guard let text = lastText, !press.busy else { return }
        closePanel()
        backToTarget()
        press.markWriting()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            MainActor.assumeIsolated {
                self?.inserter.insert(text) { [weak self] outcome in self?.inserted(outcome, untranslated: false) }
            }
        }
    }

    func retry() {
        guard let audio = retryAudio else { return }
        closePanel()
        backToTarget()
        process(audio, pace: 0)
    }

    private func backToTarget() {
        if let app = targetApp, !app.isTerminated, !app.isActive { app.activate() }
    }

    private func process(_ pcm: Data, pace: Double) {
        guard let key = googleKey() else { return debugFail("dictation: no Google key", code: "no_key") }
        guard !press.busy else { return debugFail("dictation: busy", code: "busy") }
        press.markWriting()
        heard.reset()
        heard.add(pcm)
        retryAudio = nil
        canRetry = false
        phase = .writing
        indicator.show(.writing(nil))
        let setup = settings.setup(terms: terms())
        Task { [weak self] in
            let result = await DictationRun.run(pcm: pcm, setup: setup, auth: .key(key), pace: pace)
            guard let self else { return }
            debugLog(String(format: "dictation: recording of %.1f s, ready %.2f s, text %.2f s after the end%@", Double(pcm.count) / 32_000,
                            result.ready ?? -1, result.wait ?? -1, result.problem.map { ", problem: \($0)" } ?? ""))
            self.transcript = DictationTranscript(mode: setup.mode)
            if !result.text.isEmpty { self.transcript.take(.text(result.text, language: result.language)) }
            self.transcript.take(.complete)
            self.releasedAt = Date()
            self.conclude(problem: result.problem)
        }
    }

    func dictate(file url: URL) {
        guard let pcm = DictationAudio.pcm16(url: url) else { return debugFail("dictateFile: unreadable \(url.path)", code: "bad_argument") }
        targetApp = NSWorkspace.shared.frontmostApplication
        process(pcm, pace: 0.1)
    }

    func debugState() -> [String: Any] {
        [
            "enabled": settings.enabled, "key": settings.key.display, "armed": armed, "phase": "\(phase)",
            "trusted": trusted, "pane": PermissionPane.accessibility, "keyNeedsPermission": keyNeedsPermission,
            "micDenied": micDenied, "mode": settings.mode.rawValue, "language": settings.language, "writeIn": settings.writeIn,
            "sounds": settings.sounds, "issue": issue.map { "\($0)" } ?? "", "indicator": indicator.state.shown.map { "\($0)" } ?? "",
            "lastText": lastText != nil, "canRetry": canRetry, "fnHasSystemAction": FnKey.hasSystemAction,
        ]
    }
}

// MARK: - Microphone

final class DictationMic: @unchecked Sendable {
    private final class Feed: @unchecked Sendable {
        let converter = PCMConverter()
        let format = DictationAudio.format
        let onAudio: @Sendable (Data, Float) -> Void
        init(_ onAudio: @escaping @Sendable (Data, Float) -> Void) { self.onAudio = onAudio }
    }

    private var engine: AVAudioEngine?

    func start(device: OutputDevice, onAudio: @escaping @Sendable (Data, Float) -> Void) -> Bool {
        stop()
        guard !device.isVirtualMic else { return false }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        AudioDevices.pinInput(engine, to: device)
        guard Self.current(engine) == device.id else {
            debugLog("dictation: could not record from \(device.name)")
            return false
        }
        let format = input.inputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { return false }
        let feed = Feed(onAudio)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buf, _ in
            let level = DictationLevel.rms(buf)
            guard let c = feed.converter.convert(buf, to: feed.format), let p = c.int16ChannelData, c.frameLength > 0 else { return }
            feed.onAudio(Data(bytes: p[0], count: Int(c.frameLength) * 2), level)
        }
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            debugLog("dictation: mic start failed: \(error)")
            return false
        }
        self.engine = engine
        return true
    }

    func stop() {
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
    }

    private static func current(_ engine: AVAudioEngine) -> AudioObjectID? {
        guard let unit = engine.inputNode.audioUnit else { return nil }
        var id = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, &size) == noErr else { return nil }
        return id
    }
}

final class DictationTake: @unchecked Sendable {
    static let limit = 16_000 * 2 * Int(DictationPress.longest + 30)
    private let lock = NSLock()
    private var data = Data()

    func add(_ pcm: Data) { lock.withLock { if data.count < Self.limit { data.append(pcm) } } }
    func reset() { lock.withLock { data = Data() } }
    var audio: Data { lock.withLock { data } }
    var count: Int { lock.withLock { data.count } }
}

final class DictationLevel: @unchecked Sendable {
    static let bars = 5
    private let lock = NSLock()
    private var values = [Float](repeating: 0, count: DictationLevel.bars)
    private var top: Float = 0

    func push(_ rms: Float) {
        let db = 20 * log10(max(rms, 1e-6))
        let v = min(1, max(0, (db + 50) / 40))
        lock.withLock {
            values = Array((values + [v]).suffix(Self.bars))
            top = max(top, rms)
        }
    }

    func reset() {
        lock.withLock {
            values = [Float](repeating: 0, count: Self.bars)
            top = 0
        }
    }

    var recent: [Float] { lock.withLock { values } }
    var peak: Float { lock.withLock { top } }

    static func rms(_ buf: AVAudioPCMBuffer) -> Float {
        guard let d = buf.floatChannelData?[0], buf.frameLength > 0 else { return 0 }
        let n = Int(buf.frameLength)
        var sum: Float = 0
        for i in 0..<n { sum += d[i] * d[i] }
        return (sum / Float(n)).squareRoot()
    }
}

// MARK: - Sounds

enum DictationSound {
    case start, stop

    func play() {
        guard let sound = NSSound(named: self == .start ? "Tink" : "Pop")?.copy() as? NSSound else { return }
        sound.volume = 0.25
        sound.play()
    }
}

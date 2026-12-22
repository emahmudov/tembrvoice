import AppKit
import AVFoundation
import Carbon.HIToolbox
import CoreAudio

// MARK: - What stops dictation

enum DictationIssue: Equatable {
    case noKey, micDenied, keyPermission, keyTaken, relaunch, accessibility

    static func first(key: Bool, micDenied: Bool, keyPermission: Bool, keyTaken: Bool, relaunch: Bool, trusted: Bool) -> DictationIssue? {
        if !key { return .noKey }
        if micDenied { return .micDenied }
        if keyPermission { return .keyPermission }
        if keyTaken { return .keyTaken }
        if relaunch { return .relaunch }
        return trusted ? nil : .accessibility
    }

    var title: String {
        switch self {
        case .noKey: "Add your Google key"
        case .micDenied: "Tembr can't use your microphone"
        case .keyPermission: "The dictation key needs permission"
        case .keyTaken: "Another app uses the dictation key"
        case .relaunch: "If the dictation key does nothing, reopen Tembr"
        case .accessibility: "Let Tembr type for you"
        }
    }

    var detail: String {
        switch self {
        case .noKey: "Google writes down what you say. Add the key in Settings."
        case .micDenied: "Allow it in System Settings, under Privacy & Security, Microphone."
        case .keyPermission: "Turn on Tembr under Privacy & Security, Input Monitoring."
        case .keyTaken: "Pick another key for dictation in Settings."
        case .relaunch: "macOS sometimes lets Tembr notice the key only after Tembr is reopened."
        case .accessibility: "Turn on Tembr under Privacy & Security, \(PermissionPane.accessibility). Until then, the text is copied for you to paste."
        }
    }

    var fix: String {
        switch self {
        case .noKey: "Add key"
        case .keyTaken: "Open Settings"
        case .relaunch: "Reopen Tembr"
        case .micDenied, .accessibility, .keyPermission: "Open System Settings"
        }
    }
}

// MARK: - What went wrong at Google, in words

enum DictationTrouble {
    static let noAnswer = "no answer"

    static func kind(_ reason: String) -> LiveTrouble {
        if reason.hasPrefix("HTTP "), let status = Int(reason.dropFirst(5)) {
            switch status {
            case 401, 403: return .key
            case 429: return .quota
            default: return .stopped(reason)
            }
        }
        return LiveTrouble(reason: reason)
    }

    static func keepsWords(_ reason: String?) -> Bool { reason.map(kind) != .region }

    static func message(_ reason: String?, kept: Bool, now: Date = Date(), calendar: Calendar = .current) -> String {
        let retry = "Your words are kept: open Tembr in the menu bar and choose Try again"
        switch reason.map(kind) {
        case .key?:
            return "Google didn't accept your key. " + (kept ? "Replace it in Settings, then choose Try again in the menu bar." : "Replace it in Tembr Settings.")
        case .region?:
            return "Google doesn't offer its live dictation in your country."
        case .quota?:
            let reset = Dictation.resumes(DictationTranslation.dailyReset(after: now), now: now, calendar: calendar)
            if DictationTranslation.isDaily(reason ?? "") {
                return "Your Google key used up its daily limit for dictation. It resets \(reset)." + (kept ? " Your words are kept for Try again." : "")
            }
            let daily = reset == Dictation.inAMinute ? "" : ", or \(reset) for a daily limit"
            return "Your Google key reached its limit. " + (kept ? "Your words are kept for Try again" : "Try again") + " in a minute\(daily)."
        default:
            let start = reason == noAnswer ? "Google didn't answer in time." : "Couldn't reach Google."
            return start + " " + (kept ? "\(retry)." : "Check the internet connection and try again.")
        }
    }
}

// MARK: - The parts a press starts and stops

protocol DictationStream: AnyObject, Sendable {
    func append(_ pcm: Data)
    func finish()
    func cancel()
}

extension DictationSession: DictationStream {}

protocol DictationMicrophone: AnyObject {
    func start(device: OutputDevice, onAudio: @escaping @Sendable (Data, Float) -> Void) -> Bool
    func stop()
}

extension DictationMic: DictationMicrophone {}

final class DictationSink: @unchecked Sendable {
    private let lock = NSLock()
    private var stream: DictationStream?
    private var waiting = Data()
    private var closed = false

    func add(_ pcm: Data) {
        lock.withLock {
            guard !closed else { return }
            if let stream { stream.append(pcm) } else { waiting.append(pcm) }
        }
    }

    func attach(_ stream: DictationStream) {
        lock.withLock {
            guard !closed else { return }
            self.stream = stream
            if !waiting.isEmpty { stream.append(waiting) }
            waiting = Data()
        }
    }

    func close() {
        lock.withLock {
            closed = true
            stream = nil
            waiting = Data()
        }
    }
}

// MARK: - A release the key listener missed

struct DictationKeyWatch {
    static let gone = 3
    private var seen = false
    private var missing = 0

    mutating func reset() {
        seen = false
        missing = 0
    }

    mutating func released(down: Bool?) -> Bool {
        guard let down else { return false }
        if down {
            seen = true
            missing = 0
            return false
        }
        guard seen else { return false }
        missing += 1
        return missing >= Self.gone
    }

    static func flag(for keyCode: Int) -> CGEventFlags? {
        switch keyCode {
        case kVK_Function: .maskSecondaryFn
        case kVK_Command, kVK_RightCommand: .maskCommand
        case kVK_Option, kVK_RightOption: .maskAlternate
        case kVK_Control, kVK_RightControl: .maskControl
        default: nil
        }
    }

    static func modifiers(for key: Shortcut) -> Int {
        guard key.isSolo else { return key.modifiers }
        switch key.keyCode {
        case kVK_Command, kVK_RightCommand: return cmdKey
        case kVK_Option, kVK_RightOption: return optionKey
        case kVK_Control, kVK_RightControl: return controlKey
        default: return 0
        }
    }

    static func isDown(_ key: Shortcut) -> Bool? {
        if key.isSolo {
            guard let flag = flag(for: key.keyCode) else { return nil }
            return CGEventSource.flagsState(.combinedSessionState).contains(flag)
        }
        return CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(key.keyCode))
    }
}

// MARK: - Dictation

@MainActor
final class Dictation: ObservableObject {
    enum Phase: Equatable { case idle, listening, writing, translating }

    static let tail = 0.12
    static let cueDelay = 0.2
    static let openAfter = 0.25
    static let silentAfter = 6.0
    static let warnBefore = 30.0
    static let quietLevel: Float = 0.003
    static let pasteLastAfter = 0.35
    static let frontWait = 2.0

    nonisolated static func answerLimit(held: Double) -> Double { min(30, 8 + held / 10) }

    let settings: DictationSettings
    let level = DictationLevel()
    lazy var indicator = DictationIndicator(level: level)
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var trusted = AXIsProcessTrusted()
    @Published private(set) var keyNeedsPermission = false
    @Published private(set) var keyTaken = false
    @Published private(set) var micDenied = false
    @Published private(set) var needsRelaunch = false
    @Published private(set) var clipboard: ClipboardRead = .allowed
    @Published private(set) var clipboardHint: String?
    @Published private(set) var clipboardNeedsReopen = false
    @Published private(set) var lastText: String?
    @Published private(set) var canRetry = false
    @Published private(set) var holdsCall = false
    @Published private(set) var writeInPaused: DictationTranslation.Limit? {
        didSet { if writeInPaused != oldValue { watchPause() } }
    }

    var googleKey: () -> String? = { nil }
    var terms: () -> [String] = { [] }
    var inputDevice: () -> OutputDevice? = { nil }
    var talking: () -> Bool = { false }
    var talkKey: () -> Shortcut = { .defaultTalk }
    var talkLanguage: () -> String? = { nil }
    var openSettings: () -> Void = {}
    var closePanel: () -> Void = {}
    var relaunch: () -> Void = {}
    var holdChanged: (Bool) -> Void = { _ in }
    var makeSession: (LiveAuth, DictationSetup, @escaping @Sendable (DictationSession.Event) -> Void) -> DictationStream = {
        DictationSession(auth: $0, setup: $1, onEvent: $2)
    }
    var runRecording: (Data, DictationSetup, LiveAuth, Double, Double) async -> DictationRun.Result = {
        await DictationRun.run(pcm: $0, setup: $1, auth: $2, pace: $3, limit: $4)
    }
    var translate: (String, String?, String, String) async -> DictationTranslation.Outcome = {
        await DictationTranslation.translate($0, from: $1, to: $2, key: $3)
    }
    var writeInLimit: () -> DictationTranslation.Limit? = { DictationTranslation.quota.paused(at: Date()) }
    var forgetLimits: () -> Void = { DictationTranslation.quota.reset() }
    var warm: (String) -> Void = { DictationTranslation.warm(key: $0) }
    var pickMicrophone: (() -> OutputDevice?)?
    var isFront: (pid_t) -> Bool = { NSWorkspace.shared.frontmostApplication?.processIdentifier == $0 }
    var activate: (NSRunningApplication) -> Void = { if !$0.isActive { $0.activate() } }
    var keyIsDown: (Shortcut) -> Bool? = DictationKeyWatch.isDown
    var secureInput: () -> Bool = { IsSecureEventInputEnabled() }
    var defaults = UserDefaults.standard
    var tail = Dictation.tail
    var openAfter = Dictation.openAfter
    var answerLimit: (Double) -> Double = Dictation.answerLimit(held:)
    var clock: () -> Date = { Date() }
    var pasteLastAfter = Dictation.pasteLastAfter
    var frontWait = Dictation.frontWait
    lazy var returnApp: () -> NSRunningApplication? = { [weak self] in self?.appToReturnTo() }

    private let combo = HotKey(id: 3, shortcut: DictationKeys.preferred[1])
    private let escapeKey = HotKey(id: 4, shortcut: Shortcut(keyCode: kVK_Escape, modifiers: 0))
    private let solo = SoloKey()
    private var press = DictationPress()
    private var pressNumber = 0
    private var translation: Task<Void, Never>?
    private var pauseEnds: Timer?
    private let mic: DictationMicrophone
    private let heard = DictationTake()
    private var sink = DictationSink()
    private var session: DictationStream?
    private var waitingOpen: (id: Int, key: String, setup: DictationSetup)?
    private var sessionID = 0
    private var generation = 0
    private var transcript = DictationTranscript(mode: .smart)
    private var keyWatch = DictationKeyWatch()
    private var escapes: [Any] = []
    private var poll: Timer?
    private var watch: Timer?
    private var answerTimer: DispatchWorkItem?
    private var suspended = false
    private var holdingMic = false
    private var keyHeld = false
    private var pressedAt = Date()
    private var releasedAt: Date?
    private var readyAt: Date?
    private var cued = false
    private var warned = false
    private var warnedLong = false
    private var heldTooLong = false
    private var secureAtStart = false
    private var retryAudio: Data?
    private var releaseTarget: FocusTarget?
    private var pressTarget: FocusTarget?
    private var grantedWhileRunning = false
    private var clipboardAsked = false
    private var lastOtherApp: NSRunningApplication?
    private var activation: NSObjectProtocol?
    private var keySaved: NSObjectProtocol?
    private var woke: NSObjectProtocol?
    lazy var inserter = TextInserter(focus: SystemFocus(), board: SystemPasteboard())

    static let toldKey = "dictationWriteInToldOn"

    private var toldOn: Date? {
        get { defaults.object(forKey: Self.toldKey) as? Date }
        set { defaults.set(newValue, forKey: Self.toldKey) }
    }

    init(settings: DictationSettings, mic: DictationMicrophone = DictationMic()) {
        self.settings = settings
        self.mic = mic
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
        escapeKey.onDown = { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.cancelled(byEscape: true) } }
        }
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            lastOtherApp = front
        }
        activation = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                                        object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            MainActor.assumeIsolated { self?.lastOtherApp = app }
        }
        keySaved = NotificationCenter.default.addObserver(forName: GoogleKey.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.keyChanged() }
        }
        woke = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refresh()
                self?.watchPause()
            }
        }
    }

    var holding: Bool { press.holding }
    var armed: Bool { settings.enabled && !suspended && (combo.isRegistered || solo.isRunning) }

    var issue: DictationIssue? {
        guard settings.enabled else { return nil }
        return DictationIssue.first(key: googleKey() != nil, micDenied: micDenied, keyPermission: keyNeedsPermission,
                                    keyTaken: keyTaken, relaunch: needsRelaunch, trusted: trusted)
    }

    var asksForClipboard: Bool { settings.enabled && trusted && (clipboard != .allowed || clipboardNeedsReopen) }

    func fix(_ issue: DictationIssue) {
        switch issue {
        case .noKey, .keyTaken: openSettings()
        case .micDenied:
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") { NSWorkspace.shared.open(url) }
        case .accessibility:
            if askOnce("dictationAskedAccessibility") { SystemFocus.ask() } else { SystemFocus.openSystemSettings() }
        case .keyPermission:
            if askOnce("dictationAskedInputMonitoring") { SoloKey.requestAccess() } else { SoloKey.openSystemSettings() }
        case .relaunch:
            relaunch()
        }
        watchPermissions()
    }

    private func askOnce(_ name: String) -> Bool {
        guard !defaults.bool(forKey: name) else { return false }
        defaults.set(true, forKey: name)
        return true
    }

    static let copyFirst = "Copy something in another app first, then click Allow… again: macOS lists Tembr under Paste from Other Apps only after it has asked once."

    var openPasteSettings: () -> Void = {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard") { NSWorkspace.shared.open(url) }
    }

    func allowClipboard() {
        clipboardAsked = true
        clipboardHint = nil
        let board = inserter.board
        switch ClipboardAsk.next(behavior: board.behavior, holds: board.holds) {
        case .copyFirst:
            clipboardHint = Self.copyFirst
            debugLog("dictation: clipboard permission needs another app's copy first")
        case .read:
            _ = board.readOnce()
            refresh()
            if clipboard != .allowed { openPasteSettings() }
        case .openSettings:
            refresh()
            if clipboard != .allowed { openPasteSettings() }
        }
        watchPermissions()
    }

    // MARK: Turning it on

    func setEnabled(_ on: Bool) {
        settings.enabled = on
        if on {
            if let spoken = talkLanguage() { settings.adoptTalkLanguage(spoken) }
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.refresh() } }
                }
            }
        } else {
            if press.holding { cancelled(byEscape: false) }
            generation += 1
            answerTimer?.cancel()
            answerTimer = nil
            translation?.cancel()
            translation = nil
            endSession()
            heard.reset()
            inserter.forget()
            transcript = DictationTranscript(mode: settings.mode)
            lastText = nil
            retryAudio = nil
            canRetry = false
            clipboardHint = nil
            keyHeld = false
            holdCall(false)
            if press.busy {
                press.written()
                phase = .idle
                indicator.hide()
            }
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
        let read = inserter.board.reading
        if read != clipboard {
            if read == .allowed, inserter.board.behavior == 2 { clipboardNeedsReopen = true }
            clipboard = read
        }
        if read == .allowed, clipboardHint != nil { clipboardHint = nil }
        let reopen = grantedWhileRunning && solo.isRunning && !solo.heardEvent
        if reopen != needsRelaunch { needsRelaunch = reopen }
        let paused = writeInLimit() ?? writeInPaused.flatMap { $0.until > clock() ? $0 : nil }
        if paused != writeInPaused { writeInPaused = paused }
    }

    func keyChanged() {
        forgetLimits()
        toldOn = nil
        if writeInPaused != nil { writeInPaused = nil }
        debugLog("dictation: the Google key changed, Write in asks Google again")
    }

    private func watchPause() {
        pauseEnds?.invalidate()
        pauseEnds = nil
        guard let limit = writeInPaused else { return }
        let left = max(0.05, limit.until.timeIntervalSince(clock()) + 0.05)
        let timer = Timer(timeInterval: left, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        pauseEnds = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func watchPermissions() {
        let waiting = settings.enabled && (!AXIsProcessTrusted() || keyNeedsPermission || needsRelaunch || (clipboardAsked && clipboard != .allowed))
        guard waiting else {
            poll?.invalidate()
            poll = nil
            return
        }
        guard poll == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.keyNeedsPermission, SoloKey.allowed {
                    self.grantedWhileRunning = true
                    self.apply()
                }
                self.refresh()
                let clipboardDone = !self.clipboardAsked || self.clipboard == .allowed
                if !self.settings.enabled || (self.trusted && !self.keyNeedsPermission && !self.needsRelaunch && clipboardDone) {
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

    func keyDown() {
        let busyWithCall = talking()
        guard press.down(at: clock(), enabled: settings.enabled, talking: busyWithCall) == .open else {
            if busyWithCall, settings.enabled, !press.busy {
                indicator.show(.notice(Self.talkKeyHeld, problem: false), for: 2.5)
            }
            return
        }
        pressNumber += 1
        keyHeld = true
        holdCall(true)
        keyWatch.reset()
        startWatch()
        guard let key = googleKey() else {
            refuse("Add your Google key in Tembr Settings to dictate.", for: 4)
            return
        }
        refresh()
        if micDenied {
            refuse(Self.micDenied, for: 5)
            return
        }
        begin(key: key)
    }

    private func refuse(_ text: String, for seconds: Double) {
        press = DictationPress()
        indicator.show(.notice(text, problem: true), for: seconds)
    }

    private func microphone() -> OutputDevice? {
        if let pickMicrophone { return pickMicrophone() }
        return DictationMicChoice.pick(chosen: inputDevice(), inputs: AudioDevices.inputs(), builtIn: {
            AudioDevices.transport($0.id) == kAudioDeviceTransportTypeBuiltIn
        }, virtual: {
            [kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate].contains(AudioDevices.transport($0.id))
        })
    }

    private var listeningNote: String? {
        let writeIn = writeInPaused == nil ? settings.writeInName.map { "Types in \($0)" } : "Write in is paused"
        let notes = [settings.writeIn.isEmpty ? nil : writeIn, secureAtStart ? "Secure typing is on: it will be copied" : nil]
        let joined = notes.compactMap { $0 }.joined(separator: " · ")
        return joined.isEmpty ? nil : joined
    }

    private func begin(key: String) {
        let setup = settings.setup(terms: terms())
        transcript = DictationTranscript(mode: setup.mode)
        pressedAt = clock()
        readyAt = nil
        releasedAt = nil
        cued = false
        warned = false
        warnedLong = false
        heldTooLong = false
        secureAtStart = secureInput()
        releaseTarget = nil
        pressTarget = nil
        heard.reset()
        guard let device = microphone() else {
            refuse("No microphone found. Connect one and try again.", for: 4)
            return
        }
        sessionID += 1
        let id = sessionID
        let sink = DictationSink()
        self.sink = sink
        let level = self.level, heard = self.heard
        level.reset()
        guard mic.start(device: device, onAudio: { pcm, rms in
            sink.add(pcm)
            heard.add(pcm)
            level.push(rms)
        }) else {
            sink.close()
            refuse("Tembr couldn't open \(device.name). Check it in System Settings, Sound.", for: 5)
            return
        }
        holdingMic = true
        if !settings.writeIn.isEmpty, writeInPaused == nil { warm(key) }
        phase = .listening
        armEscape()
        waitingOpen = (id, key, setup)
        DispatchQueue.main.asyncAfter(deadline: .now() + openAfter) { [weak self] in
            MainActor.assumeIsolated { self?.openSession(id) }
        }
        inserter.prepare { [weak self] target in
            guard let self, self.sessionID == id else { return }
            self.pressTarget = target
        }
        debugLog("dictation: listening (\(setup.mode.rawValue), languages \(setup.languages.isEmpty ? "auto" : setup.languages.joined(separator: ",")), \(setup.terms.count) words\(secureAtStart ? ", secure typing on" : ""))")
    }

    private func openSession(_ id: Int) {
        guard let open = waitingOpen, open.id == id, session == nil else { return }
        waitingOpen = nil
        let current = makeSession(.key(open.key), open.setup) { [weak self] event in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.take(event, id: id) } }
        }
        session = current
        sink.attach(current)
    }

    private func startWatch() {
        guard watch == nil else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        watch = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func tick() {
        if keyHeld, keyWatch.released(down: keyIsDown(settings.key)) {
            debugLog("dictation: the key is up, but its release did not arrive")
            solo.forgetPress()
            keyUp()
            return
        }
        guard press.holding else {
            if !keyHeld { stopWatch() }
            return
        }
        let now = clock()
        let held = now.timeIntervalSince(pressedAt)
        if press.tooLong(at: now) {
            debugLog("dictation: held for \(Int(DictationPress.longest)) s, stopping and copying")
            heldTooLong = true
            letGo()
            return
        }
        if !warnedLong && held >= DictationPress.longest - Self.warnBefore {
            warnedLong = true
            indicator.show(.notice("Dictation stops in 30 seconds. Let go of the key when you're done.", problem: false))
            return
        }
        guard held >= Self.cueDelay else { return }
        if !cued && heard.count > 0 {
            cued = true
            if !warnedLong && !(warned && level.peak < Self.quietLevel) { indicator.show(.listening(listeningNote)) }
            if settings.sounds { DictationSound.start.play() }
            debugLog(String(format: "dictation: sound flows %.2f s after the press", held))
        } else if !cued && !warned && indicator.state.shown != .starting {
            indicator.show(.starting)
        }
        if !warned && held >= Self.silentAfter && level.peak < Self.quietLevel {
            warned = true
            indicator.show(.silent)
            debugLog("dictation: no sound from the microphone after \(Int(Self.silentAfter)) s")
        } else if warned && cued && level.peak >= Self.quietLevel && indicator.state.shown == .silent {
            indicator.show(.listening(listeningNote))
        }
    }

    func keyUp() {
        keyHeld = false
        letGo()
    }

    private func letGo() {
        switch press.up(at: clock()) {
        case .quietCancel:
            stopHold()
            endSession()
            heard.reset()
            phase = .idle
            holdCall(false)
            if TapHint.take(defaults) {
                indicator.show(.notice("Hold the key while you speak, then let go.", problem: false), for: 2.5)
            } else {
                indicator.hide()
            }
            debugLog("dictation: short tap, nothing sent")
        case .finish:
            disarmEscape()
            if cued && settings.sounds { DictationSound.stop.play() }
            releaseTarget = inserter.target()
            if let at = pressTarget, let then = releaseTarget, at.element != then.element {
                debugLog("dictation: the focused element changed during the hold (text \(at.text) → \(then.text))")
            }
            phase = .writing
            indicator.show(.writing(nil))
            let id = sessionID
            DispatchQueue.main.asyncAfter(deadline: .now() + tail) { [weak self] in
                MainActor.assumeIsolated { self?.release(id: id) }
            }
        default:
            if !holdingMic { holdCall(false) }
        }
    }

    private func release(id: Int) {
        guard id == sessionID else { return }
        stopMic()
        openSession(id)
        guard let current = session else { return }
        let released = clock()
        releasedAt = released
        current.finish()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.session === current else { return }
                self.conclude(problem: DictationTrouble.noAnswer)
            }
        }
        answerTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + answerLimit(released.timeIntervalSince(pressedAt)), execute: work)
    }

    func cancelled(byEscape: Bool) {
        guard press.escape() == .cancel else { return }
        let wasCued = cued
        keyHeld = false
        stopHold()
        endSession()
        heard.reset()
        phase = .idle
        holdCall(false)
        if byEscape && wasCued {
            indicator.show(.notice("Stopped. Nothing was typed.", problem: false), for: 1.5)
        } else {
            indicator.hide()
        }
        debugLog("dictation: cancelled while holding (\(byEscape ? "esc" : "another key"))")
    }

    private func stopHold() {
        disarmEscape()
        stopMic()
    }

    private func endSession() {
        waitingOpen = nil
        sink.close()
        session?.cancel()
        session = nil
    }

    private func stopWatch() {
        watch?.invalidate()
        watch = nil
    }

    private func stopMic() {
        mic.stop()
        guard holdingMic else { return }
        holdingMic = false
        if !keyHeld { holdCall(false) }
    }

    private func holdCall(_ on: Bool) {
        guard holdsCall != on else { return }
        holdsCall = on
        holdChanged(on)
    }

    private func armEscape() {
        guard escapes.isEmpty, !escapeKey.isRegistered else { return }
        let modifiers = DictationKeyWatch.modifiers(for: settings.key)
        if escapeKey.register(Shortcut(keyCode: kVK_Escape, modifiers: modifiers)) { return }
        guard !settings.key.isSolo else { return }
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
        escapeKey.unregister()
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
                endSession()
                keepForRetry(problem: why)
                phase = .idle
                return
            }
            conclude(problem: why)
        }
    }

    private func keepForRetry(problem: String?, rough: String = "") {
        let audio = heard.audio
        heard.reset()
        retryAudio = DictationTrouble.keepsWords(problem) && !audio.isEmpty ? audio : nil
        canRetry = retryAudio != nil
        guard rough.isEmpty else {
            lastText = rough
            _ = inserter.keep(rough, .notTaken)
            indicator.show(.notice(Self.roughCopied(retry: canRetry), problem: true), for: 6)
            return
        }
        indicator.show(.notice(DictationTrouble.message(problem, kept: canRetry), problem: true), for: 6)
    }

    private func conclude(problem: String?) {
        answerTimer?.cancel()
        answerTimer = nil
        endSession()
        let text = transcript.text
        let wait = releasedAt.map { Date().timeIntervalSince($0) } ?? 0
        debugLog(String(format: "dictation: text %.2f s after release, %d chars, language %@%@", wait, text.count,
                        transcript.language ?? "-", problem.map { ", problem: \($0)" } ?? ""))
        guard !text.isEmpty else {
            if problem != nil {
                keepForRetry(problem: problem, rough: transcript.rough)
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
        let gen = generation, number = pressNumber
        guard let target = translationTarget, let key = googleKey() else {
            put(text, note: nil, generation: gen, press: number)
            return
        }
        phase = .translating
        indicator.show(.writing(Languages.name(of: target)))
        let started = Date()
        let detected = transcript.language.map(LiveInterpreter.appCode)
        translation = Task { [weak self] in
            guard let self else { return }
            let outcome = await self.translate(text, detected, target, key)
            debugLog(String(format: "dictation: translation ended in %.2f s: %@", Date().timeIntervalSince(started), Self.describe(outcome)))
            guard !Task.isCancelled else { return self.finish(number) }
            switch outcome {
            case .translated(let translated):
                self.writeInPaused = nil
                self.put(translated, note: nil, generation: gen, press: number)
            case .unchanged:
                self.writeInPaused = nil
                self.put(text, note: nil, generation: gen, press: number)
            case .failed:
                self.put(text, note: .failed, generation: gen, press: number)
            case .quota(let limit):
                self.writeInPaused = limit
                self.put(text, note: .limit(limit), generation: gen, press: number)
            }
        }
    }

    enum Untranslated: Equatable {
        case failed
        case limit(DictationTranslation.Limit)
    }

    nonisolated static func describe(_ outcome: DictationTranslation.Outcome) -> String {
        switch outcome {
        case .translated: "translated"
        case .unchanged: "unchanged, kept as said"
        case .failed: "not translated"
        case .quota(let limit): "Google's limit holds until \(limit.until)"
        }
    }

    var translationTarget: String? {
        let target = settings.writeIn
        guard !target.isEmpty else { return nil }
        let spoken = settings.language.isEmpty ? transcript.language.map(LiveInterpreter.appCode)
            : speakLanguages.first { $0.locale == settings.language }?.code
        return spoken == target ? nil : target
    }

    private func put(_ text: String, note: Untranslated?, generation gen: Int, press number: Int) {
        guard settings.enabled, gen == generation, number == pressNumber else {
            debugLog("dictation: turned off before the text arrived, nothing typed")
            finish(number)
            return
        }
        lastText = text
        if heldTooLong {
            heldTooLong = false
            inserted(inserter.keep(text, .heldTooLong), note: note, press: number)
            return
        }
        inserter.insert(text, expecting: releaseTarget) { [weak self] outcome in
            self?.inserted(outcome, note: note, press: number)
        }
    }

    private func inserted(_ outcome: TextInserter.Outcome, note: Untranslated?, press number: Int) {
        let kept = " It also stays on your clipboard."
        switch outcome {
        case .typed, .pasted(kept: false):
            if let note {
                let told = says(note)
                indicator.show(.notice(told.text, problem: true), for: told.seconds)
            } else {
                indicator.show(.done(nil), for: 0.7)
            }
        case .pasted(kept: true):
            if let note {
                indicator.show(.notice(Self.untranslatedNote(note, now: clock(), full: false) + kept, problem: true), for: 5)
            } else {
                indicator.show(.done(Self.keptNote), for: 2)
            }
        case .copied(let reason):
            indicator.show(.notice((note == nil ? "" : Self.notTranslated) + Self.copiedMessage(reason), problem: reason == .noPermission || note != nil),
                           for: 5)
        case .refused:
            indicator.show(.notice(Self.passwordField, problem: true), for: 4)
        }
        debugLog("dictation: \(outcome)\(note == nil ? "" : ", untranslated")")
        finish(number)
    }

    private func says(_ note: Untranslated) -> (text: String, seconds: Double) {
        let day = DictationTranslation.dailyReset(after: clock())
        guard case .limit = note, toldOn != day else { return (Self.untranslatedNote(note, now: clock(), full: false), 4) }
        toldOn = day
        return (Self.untranslatedNote(note, now: clock(), full: true), 8)
    }

    static let keptNote = "your clipboard now holds this text"
    static let untranslated = "Couldn't translate it this time, so it's in the language you spoke."
    static let notTranslated = "Not translated. "
    static let passwordField = "Not typed: this is a password field. Paste last dictation in the menu bar still has it."
    static let micDenied = "Tembr can't use your microphone. Allow it in System Settings, Privacy & Security, Microphone."

    static func roughCopied(retry: Bool) -> String {
        "Google didn't finish. What it wrote so far is copied" + (retry ? ", and Try again in the menu bar still has your words." : ".")
    }
    static let talkKeyHeld = "You're holding the talk key. Let go of it, then hold the dictation key."

    nonisolated static let inAMinute = "in a minute"

    nonisolated static func resumes(_ until: Date, now: Date, calendar: Calendar = .current) -> String {
        if until.timeIntervalSince(now) <= 90 { return inAMinute }
        let time = until.formatted(Date.FormatStyle(date: .omitted, time: .shortened, calendar: calendar, timeZone: calendar.timeZone))
        return calendar.isDate(until, inSameDayAs: now) ? "at \(time)" : "tomorrow at \(time)"
    }

    static func untranslatedNote(_ note: Untranslated, now: Date, full: Bool, calendar: Calendar = .current) -> String {
        guard case .limit(let limit) = note else { return untranslated }
        let when = resumes(limit.until, now: now, calendar: calendar)
        guard full else { return "Not translated: your Google key's limit for Write in resets \(when)." }
        let key = limit.free ? "your free Google key" : "your Google key"
        return "Not translated: \(key) reached its \(limit.daily ? "daily " : "")limit for Write in. It resumes \(when)."
    }

    static func pausedNote(_ limit: DictationTranslation.Limit, now: Date, calendar: Calendar = .current) -> String {
        let key = limit.free ? "your free Google key" : "your Google key"
        let why = "Write in resumes \(resumes(limit.until, now: now, calendar: calendar)): \(key) reached its \(limit.daily ? "daily " : "")limit, "
            + "so until then the text comes in the language you spoke."
        return limit.free ? why + " " + billingNote : why
    }

    static let billingNote = "A key with billing turned on has a higher limit: after you turn it on, Write in works again within half an hour."

    static func copiedMessage(_ reason: InsertPlan.KeepReason, pane: String = PermissionPane.accessibility) -> String {
        switch reason {
        case .noPermission: "Copied: press ⌘V to paste it. To type it for you, allow Tembr in \(pane)."
        case .nothingFocused, .notText, .noAnswer: "Copied: click where it goes and press ⌘V."
        case .moved: "You moved to another place, so Tembr didn't type it there. It's copied: click where it goes and press ⌘V."
        case .secureInput: "Secure typing is on here, so Tembr didn't type it. It's copied: press ⌘V where it goes."
        case .notTaken: "If the text didn't appear, it's on your clipboard: click where it goes and press ⌘V."
        case .heldTooLong: "Dictation stops after 5 minutes. The text is copied: click where it goes and press ⌘V."
        case .remote: "Copied for the remote window: paste it there with ⌘V or the paste key it uses."
        case .notFront: "Tembr couldn't bring the app to the front. It's copied: click where it goes and press ⌘V."
        }
    }

    private func done() {
        press.written()
        phase = .idle
        refresh()
    }

    private func finish(_ number: Int) {
        guard number == pressNumber, press.busy, !press.holding else { return }
        done()
    }

    // MARK: Safety nets

    private func appToReturnTo() -> NSRunningApplication? {
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            return front
        }
        return lastOtherApp.flatMap { $0.isTerminated ? nil : $0 }
    }

    private func goBack(to app: NSRunningApplication?) -> FocusTarget? {
        closePanel()
        guard let app else { return nil }
        activate(app)
        return FocusTarget(pid: app.processIdentifier)
    }

    private func whenInFront(_ target: FocusTarget?, waited: Double = 0, then work: @escaping @MainActor (Bool) -> Void) {
        let step = waited == 0 ? pasteLastAfter : 0.05
        DispatchQueue.main.asyncAfter(deadline: .now() + step) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard let pid = target?.pid, !self.isFront(pid) else { return work(true) }
                if waited + step < self.frontWait {
                    self.whenInFront(target, waited: waited + step, then: work)
                } else {
                    work(false)
                }
            }
        }
    }

    func pasteLast() {
        guard let text = lastText, settings.enabled, !press.busy else { return }
        let target = goBack(to: returnApp())
        let gen = generation
        pressNumber += 1
        let number = pressNumber
        press.markWriting()
        phase = .writing
        whenInFront(target) { [weak self] inFront in
            guard let self else { return }
            guard gen == self.generation, self.settings.enabled else { return self.finish(number) }
            guard inFront else {
                debugLog("dictation: the app did not come to the front within \(self.frontWait) s")
                return self.inserted(self.inserter.keep(text, .notFront), note: nil, press: number)
            }
            self.inserter.insert(text, expecting: target) { [weak self] outcome in self?.inserted(outcome, note: nil, press: number) }
        }
    }

    func retry() {
        guard let audio = retryAudio, settings.enabled, googleKey() != nil, !press.busy else { return }
        process(audio, pace: 0, target: goBack(to: returnApp()))
    }

    private func process(_ pcm: Data, pace: Double, target: FocusTarget?) {
        guard let key = googleKey() else { return debugFail("dictation: no Google key", code: "no_key") }
        guard !press.busy else { return debugFail("dictation: busy", code: "busy") }
        pressNumber += 1
        let number = pressNumber
        press.markWriting()
        releaseTarget = target
        heldTooLong = false
        heard.reset()
        heard.add(pcm)
        retryAudio = nil
        canRetry = false
        phase = .writing
        indicator.show(.writing(nil))
        let setup = settings.setup(terms: terms())
        if !settings.writeIn.isEmpty, writeInPaused == nil { warm(key) }
        let gen = generation
        let limit = answerLimit(Double(pcm.count) / 32_000)
        Task { [weak self] in
            guard let self else { return }
            let result = await self.runRecording(pcm, setup, .key(key), pace, limit)
            guard gen == self.generation, self.settings.enabled, number == self.pressNumber else {
                debugLog("dictation: turned off before the recording was written, nothing kept")
                return self.finish(number)
            }
            debugLog(String(format: "dictation: recording of %.1f s, ready %.2f s, text %.2f s after the end%@", Double(pcm.count) / 32_000,
                            result.ready ?? -1, result.wait ?? -1, result.problem.map { ", problem: \($0)" } ?? ""))
            self.transcript = DictationTranscript(mode: setup.mode)
            if !result.text.isEmpty { self.transcript.take(.text(result.text, language: result.language)) }
            if !result.rough.isEmpty { self.transcript.take(.interim(result.rough)) }
            self.transcript.take(.complete)
            self.releasedAt = Date()
            self.conclude(problem: result.problem)
        }
    }

    func dictate(file url: URL) {
        guard let pcm = DictationAudio.pcm16(url: url) else { return debugFail("dictateFile: unreadable \(url.path)", code: "bad_argument") }
        process(pcm, pace: 0.1, target: inserter.target())
    }

    func debugState() -> [String: Any] {
        [
            "enabled": settings.enabled, "key": settings.key.display, "armed": armed, "phase": "\(phase)",
            "trusted": trusted, "pane": PermissionPane.accessibility, "keyNeedsPermission": keyNeedsPermission,
            "micDenied": micDenied, "mode": settings.mode.rawValue, "language": settings.language, "writeIn": settings.writeIn,
            "sounds": settings.sounds, "issue": issue.map { "\($0)" } ?? "", "indicator": indicator.state.shown.map { "\($0)" } ?? "",
            "lastText": lastText != nil, "canRetry": canRetry, "fnHasSystemAction": FnKey.hasSystemAction,
            "clipboard": "\(clipboard)", "clipboardBehavior": (inserter.board as? SystemPasteboard)?.behavior ?? -1,
            "holdsCall": holdsCall, "needsRelaunch": needsRelaunch,
            "writeInPausedUntil": writeInPaused.map { ISO8601DateFormatter().string(from: $0.until) } ?? "",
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

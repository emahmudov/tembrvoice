import AppKit
import AVFoundation
import Carbon.HIToolbox
import Foundation
import Testing
@testable import Tembr

// MARK: - Fakes for one press of the dictation key

final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []

    func add(_ item: String) { lock.withLock { items.append(item) } }
    var all: [String] { lock.withLock { items } }
}

final class StreamFake: DictationStream, @unchecked Sendable {
    private let lock = NSLock()
    private let onEvent: @Sendable (DictationSession.Event) -> Void
    private var bytes = 0
    private var ended = false
    private var dropped = false

    init(_ onEvent: @escaping @Sendable (DictationSession.Event) -> Void) { self.onEvent = onEvent }

    func append(_ pcm: Data) { lock.withLock { bytes += pcm.count } }
    func finish() { lock.withLock { ended = true } }
    func cancel() { lock.withLock { dropped = true } }

    var received: Int { lock.withLock { bytes } }
    var finished: Bool { lock.withLock { ended } }
    var cancelled: Bool { lock.withLock { dropped } }

    func send(_ event: DictationSession.Event) { onEvent(event) }
}

final class MicFake: DictationMicrophone, @unchecked Sendable {
    private let lock = NSLock()
    private var feed: (@Sendable (Data, Float) -> Void)?
    private var on = false
    var works = true
    var log: EventLog?

    func start(device: OutputDevice, onAudio: @escaping @Sendable (Data, Float) -> Void) -> Bool {
        log?.add("mic")
        guard works else { return false }
        lock.withLock {
            feed = onAudio
            on = true
        }
        return true
    }

    func stop() {
        lock.withLock {
            feed = nil
            on = false
        }
    }

    var running: Bool { lock.withLock { on } }

    func speak(_ seconds: Double, level: Float = 0.05) {
        let feed = lock.withLock { self.feed }
        feed?(Data(count: Int(seconds * 32_000)), level)
    }
}

@MainActor
final class DictationRig {
    let settings: DictationSettings
    let dictation: Dictation
    let mic = MicFake()
    let focus: FocusFake
    let board = BoardFake()
    let log = EventLog()
    var streams: [StreamFake] = []
    var holds: [Bool] = []
    var now = Date(timeIntervalSince1970: 1_798_000_000)
    var keyState: Bool?
    var panelClosed = 0

    nonisolated static func field(pid: pid_t = 501, app: String = "com.apple.Notes") -> FocusSnapshot {
        FocusSnapshot(app: app, role: "AXTextArea", canSetSelectedText: true, length: 5,
                      selection: NSRange(location: 5, length: 0), before: "o", pid: pid)
    }

    init(field: FocusSnapshot? = DictationRig.field(), store shared: UserDefaults? = nil) {
        let name = "dictation-rig-\(UUID().uuidString)"
        let store = shared ?? UserDefaults(suiteName: name)!
        if shared == nil { store.removePersistentDomain(forName: name) }
        settings = DictationSettings(defaults: store, talkKey: .rightOption)
        settings.enabled = true
        settings.sounds = false
        dictation = Dictation(settings: settings, mic: mic)
        focus = FocusFake(field)
        mic.log = log
        dictation.indicator.onScreen = false
        dictation.defaults = store
        dictation.googleKey = { "test-key" }
        dictation.pickMicrophone = { OutputDevice(id: 1, uid: "test-mic", name: "Test Mic") }
        dictation.secureInput = { false }
        dictation.warm = { _ in }
        dictation.writeInLimit = { nil }
        dictation.forgetLimits = {}
        dictation.tail = 0.01
        dictation.openAfter = 0.01
        dictation.pasteLastAfter = 0.01
        dictation.returnApp = { nil }
        dictation.inserter = TextInserter(focus: focus, board: board)
        dictation.inserter.later = { _, work in work() }
        dictation.clock = { [unowned self] in self.now }
        dictation.keyIsDown = { [unowned self] _ in self.keyState }
        dictation.closePanel = { [unowned self] in self.panelClosed += 1 }
        dictation.makeSession = { [unowned self] _, _, onEvent in
            let stream = StreamFake(onEvent)
            self.streams.append(stream)
            return stream
        }
        dictation.holdChanged = { [unowned self] held in
            self.holds.append(held)
            self.log.add(held ? "hold" : "free")
        }
    }

    func settle() async { try? await Task.sleep(for: .milliseconds(60)) }

    func hold(_ seconds: Double = 2) async {
        dictation.keyDown()
        mic.speak(0.3)
        await settle()
        now = now.addingTimeInterval(seconds)
    }

    func release() async {
        dictation.keyUp()
        await settle()
    }

    func answer(_ text: String, language: String = "en", on stream: StreamFake? = nil) async {
        let s = stream ?? streams.last
        s?.send(.wire(.ready))
        s?.send(.wire(.text(text, language: language)))
        s?.send(.wire(.complete))
        await settle()
    }

    var shown: DictationIndicator.Shown? { dictation.indicator.state.shown }

    var notice: String {
        if case .notice(let text, _) = shown { return text }
        return ""
    }
}

// MARK: - The controller, from the press to the text

@MainActor
@Suite(.serialized) struct DictationControllerTests {
    @Test func holdSpeakAndLetGoTypesTheText() async {
        let rig = DictationRig()
        await rig.hold()
        #expect(rig.holds == [true])
        #expect(rig.streams.count == 1)
        #expect(rig.streams[0].received == 9_600)
        await rig.release()
        #expect(rig.streams[0].finished)
        #expect(!rig.mic.running)
        #expect(rig.holds == [true, false])
        await rig.answer("Hello there.")
        #expect(rig.focus.typed == [" Hello there."])
        #expect(rig.dictation.lastText == "Hello there.")
        #expect(rig.shown == .done(nil))
        #expect(rig.dictation.phase == .idle)
    }

    @Test func aShortTapOpensNothingAtGoogle() async {
        let rig = DictationRig()
        rig.dictation.keyDown()
        rig.now = rig.now.addingTimeInterval(0.2)
        rig.dictation.keyUp()
        await rig.settle()
        #expect(rig.streams.isEmpty)
        #expect(!rig.mic.running)
        #expect(rig.holds == [true, false])
        #expect(rig.focus.typed.isEmpty)
    }

    @Test func escStopsWithoutTypingAndTheCallHearsYouAgain() async {
        let rig = DictationRig()
        await rig.hold()
        rig.dictation.cancelled(byEscape: true)
        await rig.settle()
        #expect(rig.streams[0].cancelled)
        #expect(rig.holds == [true, false])
        #expect(!rig.mic.running)
        rig.dictation.keyUp()
        await rig.answer("Too late.", on: rig.streams[0])
        #expect(rig.focus.typed.isEmpty)
        #expect(rig.holds == [true, false])
    }

    @Test func theCallStopsHearingYouBeforeTheMicrophoneOpens() async {
        let rig = DictationRig()
        await rig.hold()
        #expect(rig.log.all.prefix(2) == ["hold", "mic"])
        await rig.release()
        #expect(rig.log.all.last == "free")
    }

    @Test func aMicrophoneThatFailsStillKeepsTheCallPausedUntilTheKeyIsUp() async {
        let rig = DictationRig()
        rig.mic.works = false
        rig.dictation.keyDown()
        #expect(rig.holds == [true])
        #expect(rig.notice.contains("Test Mic"))
        rig.dictation.keyUp()
        #expect(rig.holds == [true, false])
        #expect(rig.streams.isEmpty)
    }

    @Test func whenGoogleDropsWhileYouHoldTheCallStaysPausedUntilYouLetGo() async {
        let rig = DictationRig()
        await rig.hold()
        rig.streams[0].send(.closed("The network connection was lost."))
        await rig.settle()
        #expect(rig.holds == [true])
        #expect(!rig.mic.running)
        #expect(rig.dictation.canRetry)
        #expect(rig.notice.contains("Try again"))
        rig.dictation.keyUp()
        #expect(rig.holds == [true, false])
    }

    @Test func textFromAnEarlierPressIsIgnored() async {
        let rig = DictationRig()
        await rig.hold()
        await rig.release()
        rig.streams[0].send(.closed("The network connection was lost."))
        await rig.settle()
        await rig.hold()
        await rig.answer("Stale words.", on: rig.streams[0])
        #expect(rig.focus.typed.isEmpty)
        await rig.release()
        await rig.answer("Fresh words.")
        #expect(rig.focus.typed == [" Fresh words."])
    }

    @Test func turningDictationOffBeforeTheTextArrivesTypesNothing() async {
        let rig = DictationRig()
        await rig.hold()
        await rig.release()
        rig.dictation.setEnabled(false)
        await rig.answer("Should not appear.")
        #expect(rig.focus.typed.isEmpty)
        #expect(rig.board.text == "the user's own copy")
        #expect(rig.dictation.lastText == nil)
    }

    @Test func movingToAnotherAppMeansTheTextIsOnlyCopied() async {
        let rig = DictationRig()
        await rig.hold()
        await rig.release()
        rig.focus.focused = DictationRig.field(pid: 777, app: "com.apple.Terminal")
        await rig.answer("rm -rf the old build")
        #expect(rig.focus.typed.isEmpty)
        #expect(rig.board.text == "rm -rf the old build")
        #expect(rig.notice == Dictation.copiedMessage(.moved))
        #expect(rig.dictation.lastText == "rm -rf the old build")
    }

    @Test func aMissedReleaseIsNoticedFromTheKeyboardState() async {
        let rig = DictationRig()
        rig.keyState = true
        await rig.hold()
        rig.dictation.tick()
        rig.keyState = false
        rig.dictation.tick()
        rig.dictation.tick()
        #expect(rig.dictation.holding)
        rig.dictation.tick()
        #expect(!rig.dictation.holding)
        await rig.settle()
        #expect(rig.streams[0].finished)
        #expect(rig.holds == [true, false])
    }

    @Test func aKeyStateThatNeverShowsTheKeyIsNotTrusted() async {
        let rig = DictationRig()
        rig.keyState = false
        await rig.hold()
        for _ in 0..<10 { rig.dictation.tick() }
        #expect(rig.dictation.holding)
        rig.dictation.cancelled(byEscape: false)
    }

    @Test func aHoldOfFiveMinutesIsCopiedNotTyped() async {
        let rig = DictationRig()
        await rig.hold(DictationPress.longest)
        rig.dictation.tick()
        await rig.settle()
        #expect(rig.streams[0].finished)
        #expect(!rig.mic.running)
        #expect(rig.holds == [true])
        await rig.answer("A very long thought.")
        #expect(rig.focus.typed.isEmpty)
        #expect(rig.board.text == "A very long thought.")
        #expect(rig.notice == Dictation.copiedMessage(.heldTooLong))
        #expect(rig.holds == [true])
        rig.dictation.keyUp()
        #expect(rig.holds == [true, false])
    }

    @Test func aKeyStillDownAfterTheFiveMinuteStopIsWatchedForItsRelease() async {
        let rig = DictationRig()
        rig.keyState = true
        await rig.hold(DictationPress.longest)
        rig.dictation.tick()
        await rig.settle()
        #expect(rig.holds == [true])
        rig.keyState = false
        for _ in 0..<DictationKeyWatch.gone { rig.dictation.tick() }
        #expect(rig.holds == [true, false])
    }

    @Test func theUserIsWarnedBeforeTheLimit() async {
        let rig = DictationRig()
        await rig.hold(DictationPress.longest - 20)
        rig.dictation.tick()
        #expect(rig.notice.contains("30 seconds"))
        rig.dictation.cancelled(byEscape: false)
    }

    @Test func noAnswerInTimeCopiesWhatGoogleWroteSoFar() async {
        let rig = DictationRig()
        rig.dictation.answerLimit = { _ in 0.3 }
        await rig.hold()
        await rig.release()
        rig.streams[0].send(.wire(.interim("Half of what I")))
        try? await Task.sleep(for: .milliseconds(450))
        #expect(rig.board.text == "Half of what I")
        #expect(rig.dictation.lastText == "Half of what I")
        #expect(rig.dictation.canRetry)
        #expect(rig.notice.contains("copied"))
        #expect(rig.dictation.phase == .idle)
    }

    @Test func theAnswerLimitGrowsWithTheHold() {
        #expect(abs(Dictation.answerLimit(held: 2) - 8.2) < 1e-9)
        #expect(Dictation.answerLimit(held: 120) == 20)
        #expect(Dictation.answerLimit(held: DictationPress.longest) == 30)
    }

    @Test func theSilenceWarningStaysUntilSoundComes() async {
        let rig = DictationRig()
        rig.dictation.keyDown()
        await rig.settle()
        rig.now = rig.now.addingTimeInterval(Dictation.silentAfter)
        rig.dictation.tick()
        #expect(rig.shown == .silent)
        rig.dictation.tick()
        #expect(rig.shown == .silent)
        rig.mic.speak(0.1)
        rig.dictation.tick()
        #expect(rig.shown == .listening(nil))
        rig.dictation.cancelled(byEscape: false)
    }

    @Test func aMicrophoneThatStartsLateButStaysSilentKeepsTheWarning() async {
        let rig = DictationRig()
        rig.dictation.keyDown()
        await rig.settle()
        rig.now = rig.now.addingTimeInterval(Dictation.silentAfter)
        rig.dictation.tick()
        #expect(rig.shown == .silent)
        rig.mic.speak(0.1, level: 0.0001)
        rig.dictation.tick()
        #expect(rig.shown == .silent)
        rig.dictation.cancelled(byEscape: false)
    }

    @Test func aPressWhileTalkingToTheCallSaysWhy() {
        let rig = DictationRig()
        rig.dictation.talking = { true }
        rig.dictation.keyDown()
        #expect(rig.holds.isEmpty)
        #expect(rig.notice == Dictation.talkKeyHeld)
    }

    @Test func secureTypingIsAnnouncedWhileYouSpeak() async {
        let rig = DictationRig()
        rig.dictation.secureInput = { true }
        await rig.hold()
        rig.dictation.tick()
        #expect(rig.shown == .listening("Secure typing is on: it will be copied"))
        rig.dictation.cancelled(byEscape: false)
    }

    @Test func writeInTranslatesOnlyWhenTheLanguagesDiffer() async {
        let rig = DictationRig()
        rig.settings.writeIn = "en"
        var detected: [String?] = []
        rig.dictation.translate = { text, spoken, target, _ in
            detected.append(spoken)
            return .translated("[\(target)] \(text)")
        }
        await rig.hold()
        await rig.release()
        await rig.answer("Salam.", language: "az")
        #expect(rig.focus.typed == [" [en] Salam."])
        await rig.hold()
        await rig.release()
        await rig.answer("Hello.", language: "en")
        #expect(rig.focus.typed.last == " Hello.")
        #expect(detected == ["az"])
    }

    @Test func tryAgainAndPasteLastCheckBeforeLeavingThePanel() async {
        let rig = DictationRig()
        rig.dictation.retry()
        rig.dictation.pasteLast()
        #expect(rig.panelClosed == 0)
        await rig.hold()
        await rig.release()
        rig.streams[0].send(.closed("The network connection was lost."))
        await rig.settle()
        #expect(rig.dictation.canRetry)
        await rig.hold()
        rig.dictation.retry()
        #expect(rig.panelClosed == 0)
        rig.dictation.cancelled(byEscape: false)
        var ran = 0
        rig.dictation.runRecording = { _, _, _, _, _ in
            ran += 1
            return DictationRun.Result(text: "Recovered words.", language: "en", ready: 0.3, wait: 0.4)
        }
        rig.dictation.retry()
        await rig.settle()
        #expect(rig.panelClosed == 1)
        #expect(ran == 1)
        #expect(rig.focus.typed.last == " Recovered words.")
        rig.dictation.pasteLast()
        await rig.settle()
        #expect(rig.panelClosed == 2)
        #expect(rig.focus.typed.last == " Recovered words.")
        #expect(rig.focus.typed.count == 2)
    }

    @Test func googlesErrorsSayWhatToDo() {
        #expect(DictationTrouble.message("API key not valid. Please pass a valid API key.", kept: true).contains("didn't accept your key"))
        #expect(DictationTrouble.message("HTTP 403", kept: true).contains("Try again"))
        #expect(DictationTrouble.kind("HTTP 401") == .key)
        #expect(DictationTrouble.kind("HTTP 429") == .quota)
        #expect(DictationTrouble.message("Resource has been exhausted (e.g. check quota).", kept: true).contains("limit"))
        #expect(DictationTrouble.message("User location is not supported for the API use.", kept: false).contains("country"))
        #expect(!DictationTrouble.keepsWords("User location is not supported for the API use."))
        #expect(DictationTrouble.keepsWords(nil))
        #expect(DictationTrouble.message(DictationTrouble.noAnswer, kept: true).hasPrefix("Google didn't answer in time."))
        #expect(DictationTrouble.message("The network connection was lost.", kept: true).hasPrefix("Couldn't reach Google."))
        #expect(DictationTrouble.message("The network connection was lost.", kept: false).contains("internet"))
    }

    @Test func everyNoticeFitsTheIndicator() {
        let font = NSFont.systemFont(ofSize: 13)
        let line = NSLayoutManager().defaultLineHeight(for: font)
        func lines(_ text: String) -> Int {
            let box = (text as NSString).boundingRect(with: NSSize(width: 380, height: 1_000), options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                      attributes: [.font: font])
            return Int((box.height / line).rounded())
        }
        let reasons = [InsertPlan.KeepReason.noPermission, .nothingFocused, .notText, .moved, .noAnswer, .secureInput, .notTaken, .heldTooLong, .remote,
                       .notFront]
        var notices: [String] = []
        for pane in ["Accessibility", "Device Control and Data Access", "System & App Protection Override"] {
            notices += reasons.map { Dictation.copiedMessage($0, pane: pane) }
            notices += reasons.map { Dictation.notTranslated + Dictation.copiedMessage($0, pane: pane) }
        }
        for reason in [nil, "HTTP 401", "HTTP 429", "Quota exceeded for quota metric 'Requests per day'", "User location is not supported for the API use.",
                       DictationTrouble.noAnswer, "The network connection was lost."] {
            notices += [DictationTrouble.message(reason, kept: true), DictationTrouble.message(reason, kept: false)]
        }
        notices += [Dictation.talkKeyHeld, Dictation.untranslated, Dictation.untranslated + " It also stays on your clipboard.", Dictation.passwordField,
                    Dictation.micDenied, Dictation.roughCopied(retry: true), Dictation.roughCopied(retry: false), DictationPill.silentText,
                    "Tembr couldn't open MacBook Pro Microphone. Check it in System Settings, Sound."]
        var pacific = Calendar(identifier: .gregorian)
        pacific.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let now = Date(timeIntervalSince1970: 1_797_951_924)
        for until in [now.addingTimeInterval(30), now.addingTimeInterval(3_600), DictationTranslation.dailyReset(after: now)] {
            for (daily, free) in [(true, true), (true, false), (false, false)] {
                let note = Dictation.Untranslated.limit(.init(until: until, daily: daily, free: free))
                notices += [Dictation.untranslatedNote(note, now: now, full: true, calendar: pacific),
                            Dictation.untranslatedNote(note, now: now, full: false, calendar: pacific),
                            Dictation.untranslatedNote(note, now: now, full: false, calendar: pacific) + " It also stays on your clipboard."]
            }
        }
        for notice in notices { #expect(lines(notice) <= 2, "\(notice)") }
        #expect(DictationTrouble.message("HTTP 403", kept: true) == "Google didn't accept your key. Replace it in Settings, then choose Try again in the menu bar.")
    }

    @Test func blockingProblemsComeBeforeTheOptionalOne() {
        func first(key: Bool = true, mic: Bool = false, permission: Bool = false, taken: Bool = false, reopen: Bool = false, trusted: Bool = false) -> DictationIssue? {
            DictationIssue.first(key: key, micDenied: mic, keyPermission: permission, keyTaken: taken, relaunch: reopen, trusted: trusted)
        }
        #expect(first(key: false) == .noKey)
        #expect(first(mic: true) == .micDenied)
        #expect(first(permission: true) == .keyPermission)
        #expect(first(taken: true) == .keyTaken)
        #expect(first(reopen: true) == .relaunch)
        #expect(first() == .accessibility)
        #expect(first(trusted: true) == nil)
    }

    @Test func recoveryLinksShowWhateverTheProblemIs() {
        #expect(DictationPanelLine.showsRecovery(enabled: true, canRetry: true, last: false))
        #expect(DictationPanelLine.showsRecovery(enabled: true, canRetry: false, last: true))
        #expect(!DictationPanelLine.showsRecovery(enabled: true, canRetry: false, last: false))
        #expect(!DictationPanelLine.showsRecovery(enabled: false, canRetry: true, last: true))
        #expect(DictationTrouble.message("The network connection was lost.", kept: true).contains("Try again"))
    }

    @Test func theFnHintShowsInThePanelOnlyWhenItMatters() {
        #expect(DictationPanelLine.showsFnHint(enabled: true, key: DictationKeys.fn, fnAction: true))
        #expect(!DictationPanelLine.showsFnHint(enabled: true, key: DictationKeys.fn, fnAction: false))
        #expect(!DictationPanelLine.showsFnHint(enabled: true, key: Shortcut(keyCode: kVK_RightCommand, modifiers: 0), fnAction: true))
        #expect(!DictationPanelLine.showsFnHint(enabled: false, key: DictationKeys.fn, fnAction: true))
    }

    @Test func aReleaseTheListenerMissedNeedsTheKeySeenFirst() {
        var watch = DictationKeyWatch()
        let seen = [false, nil, true, false, false, false].map { watch.released(down: $0) }
        #expect(seen == [false, false, false, false, false, true])
        watch.reset()
        let afterReset = watch.released(down: false)
        #expect(!afterReset)
        #expect(DictationKeyWatch.flag(for: kVK_Function) == .maskSecondaryFn)
        #expect(DictationKeyWatch.flag(for: kVK_RightCommand) == .maskCommand)
        #expect(DictationKeyWatch.modifiers(for: Shortcut(keyCode: kVK_RightOption, modifiers: 0)) == optionKey)
        #expect(DictationKeyWatch.modifiers(for: DictationKeys.fn) == 0)
        #expect(DictationKeyWatch.modifiers(for: Shortcut(keyCode: kVK_Space, modifiers: controlKey | shiftKey)) == controlKey | shiftKey)
    }

    @Test func aBrowserThatBuildsItsTreeLateStillGetsTheText() async {
        var field = DictationRig.field(pid: 900, app: "com.google.Chrome")
        field.element = FocusElement(raw: AXUIElementCreateApplication(9001))
        let rig = DictationRig(field: field)
        let webView = FocusTarget(pid: 900, element: FocusElement(raw: AXUIElementCreateApplication(9000)))
        rig.focus.targets = [webView, webView]
        await rig.hold()
        #expect(rig.focus.targetReads == 1)
        #expect(rig.focus.prepared == 1)
        await rig.release()
        #expect(rig.focus.targetReads == 2)
        await rig.answer("Hello there.")
        #expect(rig.focus.typed == [" Hello there."])
        #expect(rig.shown == .done(nil))
    }

    @Test func aRealMoveToAnotherFieldOfTheSameAppIsCaught() async {
        var first = DictationRig.field(pid: 900, app: "com.tinyspeck.slackmacgap")
        first.element = FocusElement(raw: AXUIElementCreateApplication(9101))
        let rig = DictationRig(field: first)
        await rig.hold()
        await rig.release()
        var second = first
        second.element = FocusElement(raw: AXUIElementCreateApplication(9102))
        rig.focus.focused = second
        await rig.answer("Meet at noon.")
        #expect(rig.focus.typed.isEmpty)
        #expect(rig.notice == Dictation.copiedMessage(.moved))
    }

    @Test func aPressInAnElectronAppTurnsOnNothingUntilTextGoesIn() async {
        let slack = FocusSnapshot(app: "com.tinyspeck.slackmacgap", role: "AXGroup", pid: 910, electron: true,
                                  window: "general (Channel) - Acme - Slack")
        let rig = DictationRig(field: slack)
        rig.dictation.keyDown()
        rig.now = rig.now.addingTimeInterval(0.2)
        rig.dictation.keyUp()
        await rig.settle()
        #expect(rig.focus.prepared == 1)
        #expect(rig.focus.woke.isEmpty)

        await rig.hold()
        rig.dictation.cancelled(byEscape: true)
        rig.dictation.keyUp()
        await rig.settle()
        #expect(rig.focus.prepared == 2)
        #expect(rig.focus.woke.isEmpty)

        await rig.hold()
        await rig.release()
        #expect(rig.focus.woke.isEmpty)
        let later = LaterFake()
        later.attach(rig.dictation.inserter)
        await rig.answer("On my way.")
        #expect(rig.board.pastes == 1)
        #expect(rig.focus.woke.isEmpty)
        rig.board.appReads()
        #expect(rig.focus.woke == [910])
    }

    @Test func aSlowReadInSlackAfterTheReleasePastesOnlyIntoTheSameChannel() async {
        var slack = DictationRig.field(pid: 920, app: "com.tinyspeck.slackmacgap")
        slack.electron = true
        slack.element = FocusElement(raw: AXUIElementCreateApplication(9201))
        slack.window = "general (Channel) - Acme - Slack"
        let rig = DictationRig(field: slack)
        await rig.hold()
        await rig.release()
        rig.focus.focused = FocusSnapshot(app: "com.tinyspeck.slackmacgap", pid: 920, electron: true, window: "general (Channel) - Acme - Slack", stalled: true)
        await rig.answer("On my way.")
        #expect(rig.board.pastes == 1)
        #expect(rig.notice != Dictation.copiedMessage(.moved))

        rig.focus.focused = FocusSnapshot(app: "com.tinyspeck.slackmacgap", pid: 920, electron: true, stalled: true, windowStalled: true)
        await rig.hold()
        await rig.release()
        await rig.answer("Still here.")
        #expect(rig.board.pastes == 1)
        #expect(rig.notice == Dictation.copiedMessage(.noAnswer))
        #expect(rig.board.text == "Still here.")

        rig.focus.focused = FocusSnapshot(app: "com.tinyspeck.slackmacgap", pid: 920, electron: true, window: "random (Channel) - Acme - Slack", stalled: true)
        await rig.hold()
        await rig.release()
        await rig.answer("Back soon.")
        #expect(rig.board.pastes == 1)
        #expect(rig.notice == Dictation.copiedMessage(.moved))

        rig.focus.focused = FocusSnapshot(app: "com.tinyspeck.slackmacgap", pid: 920, electron: true)
        await rig.hold()
        await rig.release()
        await rig.answer("Still there.")
        #expect(rig.board.pastes == 1)
        #expect(rig.notice == Dictation.copiedMessage(.moved))
    }

    @Test func pasteLastWaitsUntilTheAppIsInFront() async {
        let me = ProcessInfo.processInfo.processIdentifier
        let rig = DictationRig(field: DictationRig.field(pid: me))
        await rig.hold()
        await rig.release()
        await rig.answer("Once more.")
        #expect(rig.focus.typed.count == 1)
        var front = false
        rig.dictation.returnApp = { NSRunningApplication.current }
        rig.dictation.activate = { _ in }
        rig.dictation.isFront = { _ in front }
        rig.dictation.pasteLast()
        try? await Task.sleep(for: .milliseconds(150))
        #expect(rig.focus.typed.count == 1)
        #expect(rig.dictation.phase == .writing)
        front = true
        try? await Task.sleep(for: .milliseconds(150))
        #expect(rig.focus.typed == [" Once more.", " Once more."])
        #expect(rig.dictation.phase == .idle)
    }

    @Test func turningOffBeforePasteLastLandsTypesNothing() async {
        let rig = DictationRig()
        await rig.hold()
        await rig.release()
        await rig.answer("Only once.")
        rig.dictation.pasteLastAfter = 0.05
        rig.dictation.pasteLast()
        rig.dictation.setEnabled(false)
        try? await Task.sleep(for: .milliseconds(150))
        #expect(rig.focus.typed == [" Only once."])
        #expect(rig.dictation.phase == .idle)
    }

    @Test func turningOffWhileGoogleWritesKeepsNothing() async {
        let rig = DictationRig()
        rig.dictation.answerLimit = { _ in 0.2 }
        await rig.hold()
        await rig.release()
        rig.streams[0].send(.wire(.interim("Half of")))
        await rig.settle()
        rig.dictation.setEnabled(false)
        try? await Task.sleep(for: .milliseconds(350))
        #expect(rig.streams[0].cancelled)
        #expect(rig.board.text == "the user's own copy")
        #expect(rig.dictation.lastText == nil)
        #expect(!rig.dictation.canRetry)
        #expect(rig.dictation.phase == .idle)
        #expect(rig.board.forgot == 1)
    }

    @Test func tryAgainWaitsAsLongAsALiveDictationAndStopsWhenTurnedOff() async {
        let rig = DictationRig()
        await rig.hold()
        await rig.release()
        rig.streams[0].send(.closed("The network connection was lost."))
        await rig.settle()
        #expect(rig.dictation.canRetry)
        var limits: [Double] = []
        rig.dictation.runRecording = { pcm, _, _, _, limit in
            limits.append(limit)
            try? await Task.sleep(for: .milliseconds(100))
            return DictationRun.Result(text: "Late words.", language: "en", ready: 0.3, wait: 0.4)
        }
        rig.dictation.retry()
        rig.dictation.setEnabled(false)
        try? await Task.sleep(for: .milliseconds(250))
        #expect(limits.count == 1)
        if let limit = limits.first { #expect(abs(limit - Dictation.answerLimit(held: 0.3)) < 1e-6) }
        #expect(rig.focus.typed.isEmpty)
        #expect(rig.dictation.lastText == nil)
        #expect(rig.board.text == "the user's own copy")
    }

    @Test func allowReadsTheClipboardOnlyWhenAnotherAppCopiedSomething() {
        for holds in [ClipboardHolds.tembr, .nothing] {
            let rig = DictationRig()
            var opened = 0
            rig.dictation.openPasteSettings = { opened += 1 }
            rig.board.behavior = 0
            rig.board.reading = .wouldAsk
            rig.board.holds = holds
            rig.dictation.refresh()
            rig.dictation.allowClipboard()
            #expect(rig.board.reads == 0)
            #expect(opened == 0)
            #expect(rig.dictation.clipboardHint == Dictation.copyFirst)
            #expect(rig.dictation.clipboard == .wouldAsk)
        }

        let rig = DictationRig()
        var opened = 0
        rig.dictation.openPasteSettings = { opened += 1 }
        rig.board.behavior = 0
        rig.board.reading = .wouldAsk
        rig.board.holds = .tembr
        rig.dictation.refresh()
        rig.dictation.allowClipboard()
        rig.board.holds = .other
        rig.board.afterRead = (1, .wouldAsk)
        rig.dictation.allowClipboard()
        #expect(rig.board.reads == 1)
        #expect(opened == 1)
        #expect(rig.dictation.clipboardHint == nil)
        #expect(rig.dictation.clipboard == .wouldAsk)
        #expect(!rig.dictation.clipboardNeedsReopen)

        rig.board.behavior = 2
        rig.board.reading = .allowed
        rig.dictation.refresh()
        #expect(rig.dictation.clipboard == .allowed)
        #expect(rig.dictation.clipboardNeedsReopen)
    }

    @Test func aClipboardFreeToReadNeedsNoSettingsAndNoReopen() {
        let rig = DictationRig()
        var opened = 0
        rig.dictation.openPasteSettings = { opened += 1 }
        rig.board.behavior = 0
        rig.board.reading = .wouldAsk
        rig.board.holds = .other
        rig.board.afterRead = (0, .allowed)
        rig.dictation.refresh()
        rig.dictation.allowClipboard()
        #expect(rig.board.reads == 1)
        #expect(opened == 0)
        #expect(rig.dictation.clipboard == .allowed)
        #expect(!rig.dictation.clipboardNeedsReopen)

        let listed = DictationRig()
        var shown = 0
        listed.dictation.openPasteSettings = { shown += 1 }
        listed.board.behavior = 1
        listed.board.reading = .wouldAsk
        listed.dictation.refresh()
        listed.dictation.allowClipboard()
        #expect(listed.board.reads == 0)
        #expect(shown == 1)
        #expect(ClipboardAsk.next(behavior: 3, holds: .other) == .openSettings)
        #expect(ClipboardAsk.next(behavior: 0, holds: .other) == .read)
        #expect(ClipboardAsk.next(behavior: 0, holds: .nothing) == .copyFirst)
    }

    @Test func aStaleTranslationAfterTurningOffAndOnLeavesTheNextDictationAlone() async {
        let rig = DictationRig()
        rig.settings.writeIn = "en"
        let calls = EventLog()
        rig.dictation.translate = { text, _, _, _ in
            calls.add(text)
            let wait = calls.all.count == 1 ? 0.4 : 0.9
            await withCheckedContinuation { (resume: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) { resume.resume() }
            }
            return .translated("[en] \(text)")
        }
        await rig.hold()
        await rig.release()
        await rig.answer("Birinci.", language: "az")
        rig.dictation.setEnabled(false)
        rig.dictation.setEnabled(true)
        await rig.hold()
        await rig.release()
        await rig.answer("İkinci.", language: "az")
        try? await Task.sleep(for: .milliseconds(400))
        #expect(calls.all == ["Birinci.", "İkinci."])
        #expect(rig.dictation.phase == .translating)
        rig.dictation.keyDown()
        #expect(!rig.dictation.holding)
        try? await Task.sleep(for: .milliseconds(700))
        #expect(rig.focus.typed == [" [en] İkinci."])
        #expect(rig.dictation.lastText == "[en] İkinci.")
        #expect(rig.dictation.phase == .idle)
    }

    @Test func turningOffStopsTheTranslation() async {
        let rig = DictationRig()
        rig.settings.writeIn = "en"
        let log = EventLog()
        rig.dictation.translate = { _, _, _, _ in
            try? await Task.sleep(for: .seconds(3))
            log.add(Task.isCancelled ? "cancelled" : "finished")
            return .failed
        }
        await rig.hold()
        await rig.release()
        await rig.answer("Salam.", language: "az")
        rig.dictation.setEnabled(false)
        try? await Task.sleep(for: .milliseconds(150))
        #expect(log.all == ["cancelled"])
        #expect(rig.focus.typed.isEmpty)
        #expect(rig.dictation.phase == .idle)
    }

    @Test func aUsedUpLimitIsExplainedOnceAndThenNotedBriefly() async {
        let rig = DictationRig()
        rig.settings.writeIn = "en"
        let limit = DictationTranslation.Limit(until: rig.now.addingTimeInterval(4 * 3_600), daily: true, free: true)
        rig.dictation.translate = { _, _, _, _ in .quota(limit) }
        await rig.hold()
        await rig.release()
        await rig.answer("Salam.", language: "az")
        #expect(rig.focus.typed == [" Salam."])
        #expect(rig.notice == Dictation.untranslatedNote(.limit(limit), now: rig.now, full: true))
        #expect(rig.notice.contains("free Google key") && rig.notice.contains("daily limit"))
        #expect(rig.dictation.writeInPaused == limit)

        await rig.hold()
        rig.dictation.tick()
        #expect(rig.shown == .listening("Write in is paused"))
        await rig.release()
        await rig.answer("Necəsən?", language: "az")
        #expect(rig.notice == Dictation.untranslatedNote(.limit(limit), now: rig.now, full: false))
        #expect(rig.notice.hasPrefix("Not translated"))
        #expect(Dictation.pausedNote(limit, now: rig.now).contains("billing"))

        rig.now = rig.now.addingTimeInterval(5 * 3_600)
        rig.dictation.refresh()
        #expect(rig.dictation.writeInPaused == nil)
    }

    @Test func aSavedKeyEndsThePauseAndANewLimitIsExplainedAgain() async {
        let rig = DictationRig()
        rig.settings.writeIn = "en"
        var forgot = 0
        rig.dictation.forgetLimits = { forgot += 1 }
        let limit = DictationTranslation.Limit(until: rig.now.addingTimeInterval(4 * 3_600), daily: true, free: true)
        rig.dictation.translate = { _, _, _, _ in .quota(limit) }
        await rig.hold()
        await rig.release()
        await rig.answer("Salam.", language: "az")
        #expect(rig.notice == Dictation.untranslatedNote(.limit(limit), now: rig.now, full: true))
        #expect(rig.dictation.writeInPaused == limit)

        NotificationCenter.default.post(name: GoogleKey.changed, object: nil)
        await rig.settle()
        #expect(forgot == 1)
        #expect(rig.dictation.writeInPaused == nil)
        rig.dictation.refresh()
        #expect(rig.dictation.writeInPaused == nil)

        await rig.hold()
        rig.dictation.tick()
        #expect(rig.shown == .listening("Types in English"))
        await rig.release()
        await rig.answer("Necəsən?", language: "az")
        #expect(rig.notice == Dictation.untranslatedNote(.limit(limit), now: rig.now, full: true))
    }

    @Test func theLongExplanationIsShownOnceADayEvenAfterTembrReopens() async throws {
        let name = "dictation-told-\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        let first = DictationRig(store: store)
        first.settings.writeIn = "en"
        let limit = DictationTranslation.Limit(until: first.now.addingTimeInterval(4 * 3_600), daily: true, free: true)
        first.dictation.translate = { _, _, _, _ in .quota(limit) }
        await first.hold()
        await first.release()
        await first.answer("Salam.", language: "az")
        #expect(first.notice == Dictation.untranslatedNote(.limit(limit), now: first.now, full: true))
        #expect(store.object(forKey: Dictation.toldKey) as? Date == DictationTranslation.dailyReset(after: first.now))

        let reopened = DictationRig(store: store)
        reopened.now = first.now
        reopened.dictation.translate = { _, _, _, _ in .quota(limit) }
        await reopened.hold()
        await reopened.release()
        await reopened.answer("Necəsən?", language: "az")
        #expect(reopened.notice == Dictation.untranslatedNote(.limit(limit), now: reopened.now, full: false))
    }

    @Test func aPauseThatEndsWhileNobodyDictatesClearsItself() async {
        let rig = DictationRig()
        rig.settings.writeIn = "en"
        var limit = DictationTranslation.Limit(until: rig.now)
        rig.dictation.translate = { [unowned rig] _, _, _, _ in
            limit = DictationTranslation.Limit(until: rig.now.addingTimeInterval(0.1))
            return .quota(limit)
        }
        await rig.hold()
        await rig.release()
        await rig.answer("Salam.", language: "az")
        #expect(rig.dictation.writeInPaused == limit)
        rig.now = rig.now.addingTimeInterval(0.2)
        try? await Task.sleep(for: .milliseconds(400))
        #expect(rig.dictation.writeInPaused == nil)
    }

    @Test func aPauseThatEndsWhileTheMacSleepsClearsWhenItWakes() async {
        let rig = DictationRig()
        rig.settings.writeIn = "en"
        let limit = DictationTranslation.Limit(until: rig.now.addingTimeInterval(3_600))
        rig.dictation.translate = { _, _, _, _ in .quota(limit) }
        await rig.hold()
        await rig.release()
        await rig.answer("Salam.", language: "az")
        #expect(rig.dictation.writeInPaused == limit)
        rig.now = rig.now.addingTimeInterval(3_601)
        await rig.settle()
        #expect(rig.dictation.writeInPaused == limit)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        await rig.settle()
        #expect(rig.dictation.writeInPaused == nil)
    }

    @Test func onlyAFreeKeyIsToldAboutBilling() {
        let now = Date(timeIntervalSince1970: 1_797_951_924)
        let until = DictationTranslation.dailyReset(after: now)
        #expect(Dictation.pausedNote(.init(until: until, daily: true, free: true), now: now).hasSuffix(Dictation.billingNote))
        #expect(!Dictation.pausedNote(.init(until: until, daily: true, free: false), now: now).contains("billing"))
        #expect(!Dictation.pausedNote(.init(until: now.addingTimeInterval(20)), now: now).contains("billing"))
    }

    @Test func theLiveDictationSaysWhenAFreeKeysDailyLimitResets() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Baku")!
        let now = Date(timeIntervalSince1970: 1_797_951_924)
        let reset = Dictation.resumes(DictationTranslation.dailyReset(after: now), now: now, calendar: calendar)
        #expect(reset.hasPrefix("tomorrow at "))
        let daily = "Quota exceeded for metric: generativelanguage.googleapis.com/bidi_requests_free_tier, quotaId: RequestsPerDayPerProjectPerModel-FreeTier"
        #expect(DictationTrouble.kind(daily) == .quota)
        #expect(DictationTrouble.message(daily, kept: true, now: now, calendar: calendar)
                == "Your Google key used up its daily limit for dictation. It resets \(reset). Your words are kept for Try again.")
        #expect(DictationTrouble.message(daily, kept: false, now: now, calendar: calendar)
                == "Your Google key used up its daily limit for dictation. It resets \(reset).")
        #expect(DictationTrouble.message("HTTP 429", kept: false, now: now, calendar: calendar)
                == "Your Google key reached its limit. Try again in a minute, or \(reset) for a daily limit.")
        #expect(DictationTrouble.message("HTTP 429", kept: true, now: now, calendar: calendar)
                == "Your Google key reached its limit. Your words are kept for Try again in a minute, or \(reset) for a daily limit.")
        let justBefore = DictationTranslation.dailyReset(after: now).addingTimeInterval(-30)
        #expect(DictationTrouble.message("HTTP 429", kept: false, now: justBefore, calendar: calendar)
                == "Your Google key reached its limit. Try again in a minute.")
    }

    @Test func theTimeTheLimitResetsIsSaidPlainly() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Baku")!
        let now = Date(timeIntervalSince1970: 1_797_951_924)
        #expect(Dictation.resumes(now.addingTimeInterval(40), now: now, calendar: calendar) == "in a minute")
        #expect(Dictation.resumes(now.addingTimeInterval(3_600), now: now, calendar: calendar).hasPrefix("at "))
        #expect(Dictation.resumes(DictationTranslation.dailyReset(after: now), now: now, calendar: calendar).hasPrefix("tomorrow at "))
        #expect(Dictation.resumes(now.addingTimeInterval(14 * 3_600), now: now, calendar: calendar).hasPrefix("tomorrow at "))
        let minute = DictationTranslation.Limit(until: now.addingTimeInterval(20))
        #expect(Dictation.untranslatedNote(.limit(minute), now: now, full: true, calendar: calendar)
                == "Not translated: your Google key reached its limit for Write in. It resumes in a minute.")
        #expect(!Dictation.pausedNote(minute, now: now, calendar: calendar).contains("billing"))
        #expect(Dictation.untranslatedNote(.failed, now: now, full: true) == Dictation.untranslated)
    }

    @Test func textThatNeedsNoTranslationGoesInWithoutANote() async {
        let rig = DictationRig()
        rig.settings.writeIn = "en"
        rig.dictation.translate = { _, _, _, _ in .unchanged }
        await rig.hold()
        await rig.release()
        await rig.answer("Kubernetes, Docker, Terraform", language: "az")
        #expect(rig.focus.typed == [" Kubernetes, Docker, Terraform"])
        #expect(rig.shown == .done(nil))
    }

    @Test func copiedTextThatWasNotTranslatedSaysSo() async {
        let rig = DictationRig()
        rig.settings.writeIn = "en"
        rig.focus.trusted = false
        rig.dictation.translate = { _, _, _, _ in .failed }
        await rig.hold()
        await rig.release()
        await rig.answer("Salam.", language: "az")
        #expect(rig.board.text == "Salam.")
        #expect(rig.notice == Dictation.notTranslated + Dictation.copiedMessage(.noPermission))
        #expect(rig.shown == .notice(rig.notice, problem: true))
    }

    @Test func turningOffForgetsTheLastWords() async {
        let rig = DictationRig()
        await rig.hold()
        await rig.release()
        await rig.answer("Hello there.", language: "en")
        rig.settings.writeIn = "en"
        #expect(rig.dictation.translationTarget == nil)
        rig.dictation.setEnabled(false)
        #expect(rig.dictation.translationTarget == "en")
        #expect(rig.dictation.lastText == nil)
    }

    @Test func pasteLastSaysWhenTheAppDoesNotComeToTheFront() async {
        let me = ProcessInfo.processInfo.processIdentifier
        let rig = DictationRig(field: DictationRig.field(pid: me))
        await rig.hold()
        await rig.release()
        await rig.answer("Once more.")
        rig.dictation.returnApp = { NSRunningApplication.current }
        rig.dictation.activate = { _ in }
        rig.dictation.isFront = { _ in false }
        rig.dictation.frontWait = 0.1
        rig.dictation.pasteLast()
        try? await Task.sleep(for: .milliseconds(300))
        #expect(rig.focus.typed == [" Once more."])
        #expect(rig.notice == Dictation.copiedMessage(.notFront))
        #expect(rig.board.text == "Once more.")
        #expect(rig.dictation.phase == .idle)
    }

    @Test func audioBeforeTheConnectionOpensIsNotLost() {
        let sink = DictationSink()
        sink.add(Data(count: 1_000))
        let stream = StreamFake { _ in }
        sink.attach(stream)
        #expect(stream.received == 1_000)
        sink.add(Data(count: 500))
        #expect(stream.received == 1_500)
        sink.close()
        sink.add(Data(count: 500))
        #expect(stream.received == 1_500)
    }
}

// MARK: - Nothing you dictate reaches the call

@MainActor
@Suite struct DictationCallTests {
    private func buffer(_ level: Float, seconds: Double) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let frames = AVAudioFrameCount(seconds * 16_000)
        let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buf.frameLength = frames
        let d = buf.floatChannelData![0]
        for i in 0..<Int(frames) { d[i] = i % 2 == 0 ? level : -level }
        return buf
    }

    private func feed(_ speak: SpeakEngine, _ level: Float, _ seconds: Double) {
        for _ in 0..<Int((seconds / 0.01).rounded()) { speak.hear(buffer(level, seconds: 0.01)) }
    }

    @Test func handsFreeDoesNotHearWhatYouDictate() async throws {
        let speak = SpeakEngine(settings: AppSettings(), voiceMic: VoiceMic())
        var began = 0
        var cleared = 0
        speak.onLive = { phase, _, _ in
            if phase == .listening { began += 1 }
            if phase == .idle { cleared += 1 }
        }
        feed(speak, 0.0005, 3)
        speak.holdForDictation(true)
        feed(speak, 0.05, 2)
        try await Task.sleep(for: .milliseconds(80))
        #expect(began == 0)
        speak.holdForDictation(false)
        feed(speak, 0.0005, 1)
        feed(speak, 0.05, 1)
        try await Task.sleep(for: .milliseconds(80))
        #expect(began == 1)

        speak.holdForDictation(true)
        try await Task.sleep(for: .milliseconds(80))
        #expect(cleared == 1)
        feed(speak, 0.05, 2)
        speak.holdForDictation(false)
        feed(speak, 0.0005, 2)
        try await Task.sleep(for: .milliseconds(80))
        #expect(began == 1)
    }

    @Test func aPressWhileHandsFreeHearsAVoiceIsTakenAndNothingReachesTheCall() async throws {
        let speak = SpeakEngine(settings: AppSettings(), voiceMic: VoiceMic())
        var began = 0
        var cleared = 0
        speak.onLive = { phase, _, _ in
            if phase == .listening { began += 1 }
            if phase == .idle { cleared += 1 }
        }
        let rig = DictationRig()
        rig.dictation.talking = { DictationCall.busy(speak) }
        rig.dictation.holdChanged = { [unowned rig] held in
            DictationCall.hold(held, speak: speak)
            rig.holds.append(held)
        }
        feed(speak, 0.0005, 3)
        feed(speak, 0.05, 0.3)
        try await Task.sleep(for: .milliseconds(80))
        #expect(began == 1)

        await rig.hold()
        #expect(rig.holds == [true])
        #expect(cleared == 1)
        #expect(!speak.forwardOpen)
        feed(speak, 0.05, 2)
        await rig.release()
        #expect(rig.holds == [true, false])
        #expect(speak.forwardOpen)
        feed(speak, 0.0005, 2)
        try await Task.sleep(for: .milliseconds(80))
        #expect(began == 1)

        feed(speak, 0.05, 1)
        try await Task.sleep(for: .milliseconds(80))
        #expect(began == 2)
    }

    @Test func whileTheTalkKeyIsHeldTheDictationKeyWaits() async {
        let speak = SpeakEngine(settings: AppSettings(), voiceMic: VoiceMic())
        let rig = DictationRig()
        rig.dictation.talking = { DictationCall.busy(speak) }
        speak.talkKey(down: true)
        rig.dictation.keyDown()
        #expect(rig.holds.isEmpty)
        #expect(rig.notice == Dictation.talkKeyHeld)
        rig.dictation.keyUp()
        speak.talkKey(down: false)
        await rig.hold()
        #expect(rig.holds == [true])
        rig.dictation.cancelled(byEscape: false)
    }

    @Test func aSentenceDroppedBeforeItsStartArrivesLeavesNothingBehind() async throws {
        let speak = SpeakEngine(settings: AppSettings(), voiceMic: VoiceMic())
        var began = 0
        speak.onLive = { phase, _, _ in if phase == .listening { began += 1 } }
        feed(speak, 0.0005, 3)
        feed(speak, 0.05, 0.3)
        speak.holdForDictation(true)
        try await Task.sleep(for: .milliseconds(80))
        #expect(began == 0)
        speak.holdForDictation(false)
        feed(speak, 0.0005, 1)
        feed(speak, 0.05, 0.5)
        try await Task.sleep(for: .milliseconds(80))
        #expect(began == 1)
    }

    @Test func aTalkKeyReleaseTheListenerMissedDoesNotBlockDictation() async {
        let speak = SpeakEngine(settings: AppSettings(), voiceMic: VoiceMic())
        speak.talkKey(down: true)
        #expect(DictationCall.busy(speak, keyDown: true))
        #expect(DictationCall.busy(speak, keyDown: nil))
        var lost = 0
        #expect(!DictationCall.busy(speak, keyDown: false) { lost += 1 })
        #expect(lost == 1)
        #expect(!speak.keyHeld)
        #expect(!DictationCall.busy(speak, keyDown: false) { lost += 1 })
        #expect(lost == 1)

        let rig = DictationRig()
        speak.talkKey(down: true)
        rig.dictation.talking = { DictationCall.busy(speak, keyDown: false) }
        await rig.hold()
        #expect(rig.holds == [true])
        rig.dictation.cancelled(byEscape: false)
    }

    @Test func theRoomAndTheForwardedVoicePauseWithTheKey() {
        let speak = SpeakEngine(settings: AppSettings(), voiceMic: VoiceMic())
        speak.pauseForward(.dictation)
        speak.holdForDictation(true)
        #expect(!speak.forwardOpen)
        speak.resumeForward(.dictation)
        speak.holdForDictation(false)
        #expect(speak.forwardOpen)
    }
}

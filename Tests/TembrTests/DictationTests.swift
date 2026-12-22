import AppKit
import Carbon.HIToolbox
import Foundation
import Testing
@testable import Tembr

@Suite struct DictationSetupTests {
    private func transcription(_ setup: DictationSetup) throws -> [String: Any] {
        let body = try #require(setup.message["setup"] as? [String: Any])
        return try #require(body["inputAudioTranscription"] as? [String: Any])
    }

    @Test func smartModeIsTheDefaultAndListensForAnyLanguage() throws {
        let setup = DictationSetup(terms: ["Kubernetes", "ClickStack"])
        let body = try #require(setup.message["setup"] as? [String: Any])
        #expect(body["model"] as? String == "models/gemini-3.5-transcribe-live")
        #expect((body["generationConfig"] as? [String: Any])?["responseModalities"] as? [String] == ["TEXT"])
        let detection = (body["realtimeInputConfig"] as? [String: Any])?["automaticActivityDetection"] as? [String: Any]
        #expect(detection?["disabled"] as? Bool == true)
        let t = try transcription(setup)
        #expect(t["mode"] as? String == "SMART")
        #expect(t["languageCodes"] == nil)
        #expect(t["customVocabulary"] as? [String] == ["Kubernetes", "ClickStack"])
    }

    @Test func exactWordsAskForVerbatim() throws {
        #expect(try transcription(DictationSetup(mode: .exact))["mode"] as? String == "VERBATIM")
        #expect(try transcription(DictationSetup(mode: .exact))["customVocabulary"] == nil)
    }

    @Test func aChosenLanguageKeepsEnglishWordsToo() {
        #expect(DictationSetup.languages(for: "") == [])
        #expect(DictationSetup.languages(for: "tr-TR") == ["tr-TR", "en-US"])
        #expect(DictationSetup.languages(for: "ja-JP") == ["ja-JP", "en-US"])
        #expect(DictationSetup.languages(for: "en-US") == ["en-US"])
    }

    @Test func theWordListIsCleanedAndLimited() {
        let words = ["  Grafana ", "grafana", "", "x", String(repeating: "a", count: 101), "Helm"]
        #expect(DictationSetup.clean(words) == ["Grafana", "x", "Helm"])
        let many = (0..<1500).map { "term\($0)" }
        #expect(DictationSetup.clean(many).count == DictationSetup.termLimit)
    }

    @Test func audioAndTheHeldKeyMessages() throws {
        let text = String(decoding: try JSONSerialization.data(withJSONObject: DictationWire.activityStart), as: UTF8.self)
        #expect(text == #"{"realtimeInput":{"activityStart":{}}}"#)
        let end = String(decoding: try JSONSerialization.data(withJSONObject: DictationWire.activityEnd), as: UTF8.self)
        #expect(end == #"{"realtimeInput":{"activityEnd":{}}}"#)
        let audio = DictationWire.audio(Data([1, 2, 3]))
        let inner = (audio["realtimeInput"] as? [String: Any])?["audio"] as? [String: Any]
        #expect(inner?["mimeType"] as? String == "audio/pcm;rate=16000")
        #expect(inner?["data"] as? String == "AQID")
    }
}

@Suite struct DictationWireTests {
    private func parse(_ json: String) -> [DictationWire.Event] { DictationWire.parse(Data(json.utf8)) }

    @Test func googlesMessagesBecomeEvents() {
        #expect(parse(#"{"setupComplete":{}}"#) == [.ready])
        #expect(parse(#"{"serverContent":{"interimInputTranscription":{"text":"Claude Code"}}}"#) == [.interim("Claude Code")])
        #expect(parse(#"{"serverContent":{"inputTranscription":{"text":"Hola, ¿qué tal?","languageCode":"es"}},"usageMetadata":{"promptTokenCount":205}}"#)
                == [.text("Hola, ¿qué tal?", language: "es")])
        #expect(parse(#"{"serverContent":{"generationComplete":true}}"#) == [.complete])
        #expect(parse(#"{"serverContent":{"turnComplete":true}}"#) == [.complete])
        #expect(parse(#"{"goAway":{"timeLeft":"5s"}}"#) == [.leaving])
    }

    @Test func otherMessagesAreIgnored() {
        #expect(parse(#"{"serverContent":{},"voiceActivity":{"type":"ACTIVITY_START","audioOffset":"0s"}}"#) == [])
        #expect(parse(#"{"serverContent":{"interimInputTranscription":{"text":""}}}"#) == [])
        #expect(parse("not json") == [])
        #expect(parse(#"{"serverContent":{"generationComplete":false}}"#) == [])
    }

    @Test func nothingIsSentBeforeGoogleIsReady() {
        var box = DictationOutbox()
        #expect(box.add(Data(count: 5_000)) == [])
        #expect(box.held == 5_000)
        let first = box.becameReady()
        #expect(first == [.start, .audio(Data(count: 3_200))])
        #expect(box.held == 1_800)
        #expect(box.add(Data(count: 1_000)) == [])
        #expect(box.finish() == [.audio(Data(count: 2_800)), .end])
        #expect(box.add(Data(count: 3_200)) == [])
        #expect(box.finish() == [])
    }

    @Test func aShortPressStillReachesGoogle() {
        var box = DictationOutbox()
        _ = box.add(Data(count: 1_000))
        #expect(box.finish() == [])
        #expect(box.becameReady() == [.start, .audio(Data(count: 1_000)), .end])
    }

    @Test func audioGoesInTenthsOfASecond() {
        var box = DictationOutbox()
        _ = box.becameReady()
        let sent = box.add(Data(count: 3_200 * 3 + 10))
        #expect(sent == [.audio(Data(count: 3_200)), .audio(Data(count: 3_200)), .audio(Data(count: 3_200))])
    }
}

@Suite struct DictationTextTests {
    @Test func smartTextReplacesWhatCameBefore() {
        var t = DictationTranscript(mode: .smart)
        t.take(.interim("Claude Code Claude Code-dəki"))
        #expect(t.text.isEmpty)
        #expect(t.rough == "Claude Code Claude Code-dəki")
        t.take(.text("Claude Code-da", language: nil))
        t.take(.text("Claude Code-da de ki, əvvəlcə testləri yoxlasın.", language: "az"))
        t.take(.complete)
        #expect(t.text == "Claude Code-da de ki, əvvəlcə testləri yoxlasın.")
        #expect(t.language == "az")
        #expect(t.complete)
        #expect(t.rough.isEmpty)
    }

    @Test func exactTextAddsThePieces() {
        var t = DictationTranscript(mode: .exact)
        t.take(.text("Please check the logs", language: "en"))
        t.take(.text("and tell me why.", language: nil))
        #expect(t.text == "Please check the logs and tell me why.")
        #expect(t.language == "en")
        #expect(DictationTranscript.join("Привет", ", как дела?") == "Привет, как дела?")
        #expect(DictationTranscript.join("今日は", "いい天気です") == "今日はいい天気です")
        #expect(DictationTranscript.join("Hello ", "world") == "Hello world")
        #expect(DictationTranscript.join("", "Merhaba") == "Merhaba")
    }

    @Test func aSpaceIsAddedOnlyAfterAWord() {
        #expect(DictationSpacing.adjust("then commit.", after: "d") == " then commit.")
        #expect(DictationSpacing.adjust("then commit.", after: " ") == "then commit.")
        #expect(DictationSpacing.adjust("then commit.", after: "\n") == "then commit.")
        #expect(DictationSpacing.adjust("then commit.", after: "(") == "then commit.")
        #expect(DictationSpacing.adjust(", danach", after: "t") == ", danach")
        #expect(DictationSpacing.adjust("ありがとう", after: "は") == "ありがとう")
        #expect(DictationSpacing.adjust("Hello", after: nil) == "Hello")
        #expect(DictationSpacing.adjust("Hello", after: "") == "Hello")
    }
}

@Suite struct DictationKeyTests {
    private let rightCommand = Shortcut(keyCode: kVK_RightCommand, modifiers: 0)

    @Test func theTalkKeyCannotDictate() {
        #expect(DictationKeys.refusal(.rightOption, talk: .rightOption) != nil)
        #expect(DictationKeys.refusal(rightCommand, talk: .rightOption) == nil)
        #expect(DictationKeys.refusal(Shortcut(keyCode: kVK_Function, modifiers: 0), talk: .rightOption) == nil)
        #expect(DictationKeys.refusal(Shortcut(keyCode: kVK_Space, modifiers: controlKey | shiftKey), talk: .rightOption) == nil)
    }

    @Test func keysThatTypeOrStopAreRefused() {
        #expect(DictationKeys.refusal(Shortcut(keyCode: kVK_ANSI_D, modifiers: 0), talk: .rightOption) != nil)
        #expect(DictationKeys.refusal(Shortcut(keyCode: kVK_Shift, modifiers: 0), talk: .rightOption) != nil)
        #expect(DictationKeys.refusal(Shortcut(keyCode: kVK_Escape, modifiers: controlKey), talk: .rightOption) != nil)
    }

    @Test func theTalkKeyCannotTakeTheDictationKeyWhileItIsOn() {
        #expect(DictationKeys.talkRefusal(rightCommand, dictation: rightCommand, dictationOn: true) != nil)
        #expect(DictationKeys.talkRefusal(rightCommand, dictation: rightCommand, dictationOn: false) == nil)
        #expect(DictationKeys.talkRefusal(.rightOption, dictation: rightCommand, dictationOn: true) == nil)
    }

    @Test func theDefaultKeyIsFnAndNeverTheTalkKey() {
        #expect(DictationKeys.fallback(avoiding: .rightOption) == DictationKeys.fn)
        #expect(DictationKeys.fallback(avoiding: DictationKeys.fn) == rightCommand)
    }

    @Test func aHoldTypesAShortTapDoesNot() {
        var press = DictationPress()
        let t0 = Date()
        #expect(press.down(at: t0, enabled: true, talking: false) == .open)
        #expect(press.holding)
        #expect(press.up(at: t0.addingTimeInterval(0.1)) == .quietCancel)
        #expect(!press.busy)
        #expect(press.down(at: t0, enabled: true, talking: false) == .open)
        #expect(press.up(at: t0.addingTimeInterval(0.45)) == .quietCancel)
        #expect(press.down(at: t0, enabled: true, talking: false) == .open)
        #expect(press.up(at: t0.addingTimeInterval(2)) == .finish)
        #expect(press.busy && !press.holding)
        #expect(press.down(at: t0.addingTimeInterval(2.1), enabled: true, talking: false) == .ignore)
        press.written()
        #expect(press.down(at: t0.addingTimeInterval(3), enabled: true, talking: false) == .open)
    }

    @Test func escStopsOnlyWhileTheKeyIsHeld() {
        var press = DictationPress()
        #expect(press.escape() == .ignore)
        _ = press.down(at: Date(), enabled: true, talking: false)
        #expect(press.escape() == .cancel)
        #expect(press.up(at: Date()) == .ignore)
        #expect(!press.busy)
    }

    @Test func nothingStartsWhenOffOrWhileSpeakingInACall() {
        var press = DictationPress()
        #expect(press.down(at: Date(), enabled: false, talking: false) == .ignore)
        #expect(press.down(at: Date(), enabled: true, talking: true) == .ignore)
        #expect(!press.busy)
        let t0 = Date()
        _ = press.down(at: t0, enabled: true, talking: false)
        #expect(!press.tooLong(at: t0.addingTimeInterval(60)))
        #expect(press.tooLong(at: t0.addingTimeInterval(DictationPress.longest)))
    }
}

@Suite struct DictationPlannerTests {
    private func field(_ role: String = "AXTextArea", app: String = "com.apple.TextEdit") -> FocusSnapshot {
        FocusSnapshot(app: app, role: role, canSetSelectedText: true, length: 12, selection: NSRange(location: 12, length: 0))
    }

    @Test func aTextFieldGetsTheTextThroughAccessibility() {
        #expect(InsertPlanner.plan(field(), trusted: true) == .accessibility)
        #expect(InsertPlanner.plan(field("AXTextField"), trusted: true) == .accessibility)
        #expect(InsertPlanner.plan(field("AXComboBox"), trusted: true) == .accessibility)
    }

    @Test func otherwiseThePasteboardIsUsed() {
        var f = field()
        f.canSetSelectedText = false
        #expect(InsertPlanner.plan(f, trusted: true) == .paste)
        f = field()
        f.length = nil
        #expect(InsertPlanner.plan(f, trusted: true) == .paste)
        #expect(InsertPlanner.plan(field("AXWebArea", app: "com.google.Chrome"), trusted: true) == .paste)
        #expect(InsertPlanner.plan(field("AXWindow", app: "com.tinyspeck.slackmacgap"), trusted: true) == .paste)
        #expect(InsertPlanner.plan(FocusSnapshot(app: "com.microsoft.VSCode"), trusted: true) == .paste)
    }

    @Test func webPagesGetThePasteboardEvenForTextFields() {
        var f = field("AXTextArea", app: "com.google.Chrome")
        f.inWeb = true
        #expect(InsertPlanner.plan(f, trusted: true) == .paste)
    }

    @Test func passwordFieldsNeverGetText() {
        var f = field("AXTextField")
        f.subrole = "AXSecureTextField"
        #expect(InsertPlanner.plan(f, trusted: true) == .refuse)
        var g = field()
        g.secureInput = true
        #expect(InsertPlanner.plan(g, trusted: true) == .keepReady(.secureInput))
        #expect(InsertPlanner.plan(FocusSnapshot(app: "com.tembrvoice.mac", ownApp: true, ownField: .secure), trusted: true) == .refuse)
    }

    @Test func withNothingToTypeIntoTheTextIsKeptReady() {
        #expect(InsertPlanner.plan(nil, trusted: true) == .keepReady(.nothingFocused))
        #expect(InsertPlanner.plan(FocusSnapshot(), trusted: true) == .keepReady(.nothingFocused))
        #expect(InsertPlanner.plan(field("AXButton"), trusted: true) == .keepReady(.notText))
        #expect(InsertPlanner.plan(field("AXOutline", app: "com.apple.finder"), trusted: true) == .keepReady(.notText))
        #expect(InsertPlanner.plan(field("AXScrollArea", app: "com.apple.finder"), trusted: true) == .keepReady(.notText))
        #expect(InsertPlanner.plan(field("AXTextField", app: "com.apple.finder"), trusted: true) == .accessibility)
        #expect(InsertPlanner.plan(field(), trusted: false) == .keepReady(.noPermission))
    }

    @Test func tembrsOwnFieldsArePastedInto() {
        #expect(InsertPlanner.plan(FocusSnapshot(app: "com.tembrvoice.mac", ownApp: true, ownField: .text), trusted: true) == .paste)
        #expect(InsertPlanner.plan(FocusSnapshot(app: "com.tembrvoice.mac", ownApp: true), trusted: true) == .keepReady(.notText))
    }

    @Test func insertionIsCheckedByTheFieldsLengthAndCursor() {
        let before = field()
        #expect(InsertPlanner.inserted(before: before, length: 20, selection: NSRange(location: 20, length: 0)))
        #expect(InsertPlanner.inserted(before: before, length: 12, selection: NSRange(location: 5, length: 0)))
        #expect(!InsertPlanner.inserted(before: before, length: 12, selection: NSRange(location: 12, length: 0)))
        #expect(!InsertPlanner.inserted(before: before, length: nil, selection: nil))
    }
}

@MainActor
final class FocusFake: FocusSource {
    var trusted = true
    var focused: FocusSnapshot?
    var released: FocusTarget?
    var targets: [FocusTarget] = []
    var targetReads = 0
    var prepared = 0
    var woke: [pid_t] = []
    var accepts = true
    var applies = true
    var stalls = false
    var measures = 0
    var typed: [String] = []
    private var length: Int?
    private var selection: NSRange?

    init(_ focused: FocusSnapshot?) {
        self.focused = focused
        released = focused?.target
        length = focused?.length
        selection = focused?.selection
    }

    func snapshot() -> FocusSnapshot? { focused }

    func target() -> FocusTarget? {
        targetReads += 1
        return targets.isEmpty ? released : targets.removeFirst()
    }

    func prepare(_ done: @escaping @MainActor (FocusTarget?) -> Void) {
        prepared += 1
        done(target())
    }

    func wake(_ pid: pid_t) { woke.append(pid) }

    func pasted(_ text: String) {
        guard let l = length, let s = selection else { return }
        length = l - s.length + (text as NSString).length
        selection = NSRange(location: s.location + (text as NSString).length, length: 0)
    }

    func emptied() {
        length = 0
        selection = NSRange(location: 0, length: 0)
    }

    func setSelectedText(_ text: String) -> Bool {
        guard accepts else { return false }
        typed.append(text)
        if applies, let l = length, let s = selection {
            length = l - s.length + (text as NSString).length
            selection = NSRange(location: s.location + (text as NSString).length, length: 0)
        }
        return true
    }

    func measure() -> FocusReading {
        measures += 1
        return stalls ? FocusReading(stalled: true) : FocusReading(length: length, selection: selection)
    }
}

@MainActor
final class BoardFake: PasteTarget {
    static let plain = "public.utf8-plain-text"
    var items: [[String: Data]]? = [[BoardFake.plain: Data("the user's own copy".utf8)]]
    var changeCount = 1
    var reading = ClipboardRead.allowed
    var behavior: Int?
    var holds = ClipboardHolds.other
    var afterRead: (behavior: Int?, reading: ClipboardRead)?
    var reads = 0
    var forgot = 0
    var offered = false
    var saves = 0
    var pastes = 0
    var canPaste = true
    private var reader: (@MainActor () -> Void)?

    func readOnce() -> ClipboardRead {
        reads += 1
        if let afterRead {
            behavior = afterRead.behavior
            reading = afterRead.reading
        }
        return reading
    }

    func forget() { forgot += 1 }

    func save() -> [[String: Data]]? {
        saves += 1
        return items
    }

    func put(_ text: String) -> Int {
        items = [[Self.plain: Data(text.utf8)]]
        offered = false
        changeCount += 1
        return changeCount
    }

    func offer(_ text: String, onRead: @escaping @MainActor () -> Void) -> Int {
        items = [[Self.plain: Data(text.utf8), PasteClock.concealed: Data()]]
        offered = true
        reader = onRead
        changeCount += 1
        return changeCount
    }

    func restore(_ saved: [[String: Data]]) {
        items = saved
        offered = false
        changeCount += 1
    }

    func pressPaste() -> Bool {
        guard canPaste else { return false }
        pastes += 1
        return true
    }

    func appReads() {
        let read = reader
        reader = nil
        read?()
    }

    var text: String { String(decoding: items?.first?[Self.plain] ?? Data(), as: UTF8.self) }
}

@MainActor
final class LaterFake {
    private(set) var now = 0.0
    private var pending: [(due: Double, work: @MainActor () -> Void)] = []

    func attach(_ inserter: TextInserter) {
        let start = Date(timeIntervalSince1970: 1_798_000_000)
        inserter.later = { [unowned self] delay, work in self.pending.append((self.now + delay, work)) }
        inserter.clock = { [unowned self] in start.addingTimeInterval(self.now) }
    }

    func advance(_ seconds: Double) {
        let end = now + seconds
        while let i = pending.indices.filter({ pending[$0].due <= end + 1e-9 }).min(by: { pending[$0].due < pending[$1].due }) {
            let next = pending.remove(at: i)
            now = max(now, next.due)
            next.work()
        }
        now = end
    }

    var waiting: Int { pending.count }
}

@MainActor
@Suite struct DictationInsertTests {
    private func field(app: String = "com.apple.Notes", pid: pid_t = 501) -> FocusSnapshot {
        FocusSnapshot(app: app, role: "AXTextArea", canSetSelectedText: true, length: 5,
                      selection: NSRange(location: 5, length: 0), before: "o", pid: pid)
    }

    private func webField() -> FocusSnapshot {
        FocusSnapshot(app: "com.google.Chrome", role: "AXTextArea", canSetSelectedText: true, length: 5,
                      selection: NSRange(location: 5, length: 0), before: "o", inWeb: true, pid: 502)
    }

    private func pasteOnly() -> FocusSnapshot {
        var f = field()
        f.canSetSelectedText = false
        return f
    }

    private func run(_ inserter: TextInserter, _ text: String, expecting: FocusTarget? = nil) -> TextInserter.Outcome? {
        var outcome: TextInserter.Outcome?
        inserter.later = { _, work in work() }
        inserter.insert(text, expecting: expecting) { outcome = $0 }
        return outcome
    }

    private func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }

    @Test func accessibilityTypesWithASpaceAfterAWord() {
        let focus = FocusFake(field())
        let board = BoardFake()
        #expect(run(TextInserter(focus: focus, board: board), "Ciao a tutti.") == .typed)
        #expect(focus.typed == [" Ciao a tutti."])
        #expect(board.pastes == 0 && board.saves == 0)
        #expect(board.text == "the user's own copy")
    }

    @Test func whenTheAppIgnoresTheTextItIsPastedAndTheCopyComesBack() {
        let focus = FocusFake(field())
        focus.applies = false
        let board = BoardFake()
        let inserter = TextInserter(focus: focus, board: board)
        let later = LaterFake()
        later.attach(inserter)
        var outcome: TextInserter.Outcome?
        inserter.insert("Merci beaucoup.") { outcome = $0 }
        later.advance(TextInserter.checkAfter)
        #expect(outcome == nil)
        #expect(board.pastes == 1 && board.offered)
        #expect(board.text == " Merci beaucoup.")
        board.appReads()
        focus.pasted(" Merci beaucoup.")
        #expect(outcome == .pasted(kept: false))
        later.advance(PasteClock.soonest - 0.01)
        #expect(board.text == " Merci beaucoup.")
        later.advance(0.02)
        #expect(board.text == "the user's own copy")
    }

    @Test func theClipboardComesBackOnlyAfterTheAppHasTakenTheText() {
        #expect(near(PasteClock.restoreDelay(readAfter: 0.05, slow: false), 0.55))
        #expect(near(PasteClock.restoreDelay(readAfter: 0.05, slow: true), 1.45))
        #expect(near(PasteClock.restoreDelay(readAfter: 2.0, slow: false), PasteClock.settle))
        #expect(near(PasteClock.restoreDelay(readAfter: 2.0, slow: true), PasteClock.settle))
        #expect(PasteClock.limit(slow: false) == 3 && PasteClock.limit(slow: true) == 5)

        let board = BoardFake()
        let focus = FocusFake(webField())
        let inserter = TextInserter(focus: focus, board: board)
        let later = LaterFake()
        later.attach(inserter)
        var outcome: TextInserter.Outcome?
        inserter.insert("Hallo zusammen.") { outcome = $0 }
        later.advance(2.4)
        #expect(outcome == nil)
        #expect(board.text == " Hallo zusammen.")
        board.appReads()
        focus.pasted(" Hallo zusammen.")
        #expect(outcome == .pasted(kept: false))
        later.advance(PasteClock.settle - 0.01)
        #expect(board.text == " Hallo zusammen.")
        later.advance(0.02)
        #expect(board.text == "the user's own copy")
        later.advance(5)
        #expect(outcome == .pasted(kept: false))
        #expect(board.text == "the user's own copy")
    }

    @Test func aBrowserThatTakesTheTextAtOnceStillGetsItsTime() {
        let board = BoardFake()
        let focus = FocusFake(webField())
        let inserter = TextInserter(focus: focus, board: board)
        let later = LaterFake()
        later.attach(inserter)
        inserter.insert("Hallo.") { _ in }
        later.advance(0.05)
        board.appReads()
        focus.pasted(" Hallo.")
        later.advance(PasteClock.soonestSlow - 0.06)
        #expect(board.text == " Hallo.")
        later.advance(0.02)
        #expect(board.text == "the user's own copy")
    }

    @Test func whenNoAppTakesThePasteTheTextStaysCopied() {
        let board = BoardFake()
        let inserter = TextInserter(focus: FocusFake(pasteOnly()), board: board)
        let later = LaterFake()
        later.attach(inserter)
        var outcome: TextInserter.Outcome?
        inserter.insert("Gracias.") { outcome = $0 }
        later.advance(PasteClock.limit - 0.01)
        #expect(outcome == nil)
        later.advance(0.02)
        #expect(outcome == .copied(.notTaken))
        #expect(board.text == " Gracias.")
        #expect(!board.offered)
        board.appReads()
        #expect(outcome == .copied(.notTaken))
        #expect(later.waiting == 0)
    }

    @Test func aNewCopyByTheUserIsNotOverwritten() {
        let board = BoardFake()
        let inserter = TextInserter(focus: FocusFake(pasteOnly()), board: board)
        let later = LaterFake()
        later.attach(inserter)
        inserter.insert("Gracias.") { _ in }
        board.appReads()
        _ = board.put("copied by the user meanwhile")
        later.advance(5)
        #expect(board.text == "copied by the user meanwhile")
    }

    @Test func aSecondPasteBeforeTheClipboardCameBackKeepsTheUsersCopy() {
        let board = BoardFake()
        let inserter = TextInserter(focus: FocusFake(pasteOnly()), board: board)
        let later = LaterFake()
        later.attach(inserter)
        inserter.insert("One.") { _ in }
        board.appReads()
        later.advance(0.1)
        inserter.insert("Two.") { _ in }
        #expect(board.saves == 1)
        #expect(board.text == " Two.")
        board.appReads()
        later.advance(5)
        #expect(board.text == "the user's own copy")
    }

    @Test func withoutLeaveToReadTheClipboardNothingIsReadAndTheTextStays() {
        for reading in [ClipboardRead.wouldAsk, .denied] {
            let board = BoardFake()
            board.reading = reading
            let inserter = TextInserter(focus: FocusFake(pasteOnly()), board: board)
            let later = LaterFake()
            later.attach(inserter)
            var outcome: TextInserter.Outcome?
            inserter.insert("Obrigado.") { outcome = $0 }
            #expect(board.saves == 0)
            board.appReads()
            #expect(outcome == .pasted(kept: true))
            later.advance(10)
            #expect(board.text == " Obrigado.")
            #expect(board.saves == 0)
        }
    }

    @Test func aPasswordOnTheClipboardIsNotPutBack() {
        let board = BoardFake()
        board.items = [[BoardFake.plain: Data("hunter2".utf8), PasteClock.concealed: Data()]]
        let inserter = TextInserter(focus: FocusFake(pasteOnly()), board: board)
        let later = LaterFake()
        later.attach(inserter)
        var outcome: TextInserter.Outcome?
        inserter.insert("Thanks.") { outcome = $0 }
        board.appReads()
        later.advance(5)
        #expect(outcome == .pasted(kept: true))
        #expect(board.text == " Thanks.")
    }

    @Test func aClipboardTooBigToKeepIsLeftAlone() {
        let board = BoardFake()
        board.items = nil
        let inserter = TextInserter(focus: FocusFake(pasteOnly()), board: board)
        let later = LaterFake()
        later.attach(inserter)
        var outcome: TextInserter.Outcome?
        inserter.insert("Thanks.") { outcome = $0 }
        board.appReads()
        later.advance(5)
        #expect(outcome == .pasted(kept: true))
        #expect(board.text == " Thanks.")
    }

    @Test func whetherTembrMayReadTheClipboard() {
        #expect(ClipboardRead.decide(behavior: nil, major: 14, freeHere: false) == .allowed)
        #expect(ClipboardRead.decide(behavior: 0, major: 15, freeHere: false) == .allowed)
        #expect(ClipboardRead.decide(behavior: 0, major: 27, freeHere: false) == .wouldAsk)
        #expect(ClipboardRead.decide(behavior: 0, major: 27, freeHere: true) == .allowed)
        #expect(ClipboardRead.decide(behavior: 1, major: 27, freeHere: true) == .wouldAsk)
        #expect(ClipboardRead.decide(behavior: 2, major: 27, freeHere: false) == .allowed)
        #expect(ClipboardRead.decide(behavior: 3, major: 27, freeHere: true) == .denied)
    }

    @Test func theTextGoesNowhereIfYouMovedToAnotherAppOrField() {
        let here = field(pid: 501)
        let elsewhere = field(app: "com.apple.Terminal", pid: 777)
        let board = BoardFake()
        let focus = FocusFake(elsewhere)
        #expect(run(TextInserter(focus: focus, board: board), "Ship it.", expecting: here.target) == .copied(.moved))
        #expect(focus.typed.isEmpty && board.pastes == 0)
        #expect(board.text == "Ship it.")

        let one = FocusElement(raw: AXUIElementCreateApplication(501))
        let two = FocusElement(raw: AXUIElementCreateApplication(502))
        var a = field(pid: 501)
        a.element = one
        var b = field(pid: 501)
        b.element = two
        #expect(InsertPlanner.plan(b, trusted: true, expected: a.target) == .keepReady(.moved))
        #expect(InsertPlanner.plan(a, trusted: true, expected: a.target) == .accessibility)
        #expect(InsertPlanner.plan(a, trusted: true, expected: FocusTarget(pid: 501)) == .accessibility)
        #expect(InsertPlanner.plan(a, trusted: true, expected: nil) == .accessibility)
        #expect(FocusTarget(pid: 501, element: FocusElement(raw: AXUIElementCreateApplication(501)), text: true) == a.target)
    }

    @Test func withinOneAppAMoveAwayFromATextFieldCounts() {
        var field = field(pid: 501)
        field.element = FocusElement(raw: AXUIElementCreateApplication(601))
        let webView = FocusTarget(pid: 501, element: FocusElement(raw: AXUIElementCreateApplication(602)), text: false)
        #expect(webView.change(to: field.target) == .same)
        #expect(InsertPlanner.plan(field, trusted: true, expected: webView) == .accessibility)

        var other = field
        other.element = FocusElement(raw: AXUIElementCreateApplication(603))
        #expect(field.target.change(to: other.target) == .moved)
        #expect(InsertPlanner.plan(other, trusted: true, expected: field.target) == .keepReady(.moved))

        var canvas = FocusSnapshot(app: "com.apple.Notes", role: "AXGroup", pid: 501)
        canvas.element = FocusElement(raw: AXUIElementCreateApplication(604))
        #expect(field.target.change(to: canvas.target) == .moved)
        #expect(InsertPlanner.plan(canvas, trusted: true, expected: field.target) == .keepReady(.moved))
        #expect(webView.change(to: canvas.target) == .same)

        var nothing = field
        nothing.element = nil
        #expect(field.target.change(to: nothing.target) == .same)

        var elsewhere = other
        elsewhere.pid = 777
        #expect(InsertPlanner.plan(elsewhere, trusted: true, expected: webView) == .keepReady(.moved))
        #expect(InsertPlanner.isText(role: "AXGroup", subrole: "AXSearchField"))
        #expect(!InsertPlanner.isText(role: nil, subrole: nil))
    }

    @Test func inElectronAppsAnotherConversationOrAnUnknownFieldMeansACopy() {
        var slack = field(app: "com.tinyspeck.slackmacgap", pid: 640)
        slack.electron = true
        slack.element = FocusElement(raw: AXUIElementCreateApplication(641))
        slack.window = "general (Channel) - Acme - Slack"
        var sameBox = slack
        sameBox.role = "AXTextArea"
        #expect(slack.target.change(to: sameBox.target) == .same)

        var otherChannel = slack
        otherChannel.window = "random (Channel) - Acme - Slack"
        #expect(slack.target.change(to: otherChannel.target) == .moved)
        #expect(InsertPlanner.plan(otherChannel, trusted: true, expected: slack.target) == .keepReady(.moved))

        var lost = slack
        lost.element = nil
        #expect(slack.target.change(to: lost.target) == .moved)

        var noTree = FocusSnapshot(app: "com.tinyspeck.slackmacgap", role: "AXWindow", pid: 640, electron: true, window: "general (Channel) - Acme - Slack")
        noTree.element = FocusElement(raw: AXUIElementCreateApplication(642))
        var noTreeLater = noTree
        noTreeLater.element = nil
        #expect(noTree.target.change(to: noTreeLater.target) == .same)
        noTreeLater.window = "random (Channel) - Acme - Slack"
        #expect(noTree.target.change(to: noTreeLater.target) == .moved)

        var unread = slack
        unread.window = "* general (Channel) - Acme - Slack"
        #expect(slack.target.change(to: unread.target) == .same)
        #expect(InsertPlanner.windowName("● main.swift — tembr") == "main.swift — tembr")
        #expect(InsertPlanner.windowName("(3) * Inbox") == "Inbox")
        #expect(InsertPlanner.windowName("[12+] Notes") == "Notes")

        var notes = field(pid: 650)
        notes.window = "Groceries"
        var renamed = notes
        renamed.window = "Groceries — Edited"
        #expect(notes.target.change(to: renamed.target) == .same)
    }

    @Test func aSlowReadInTheSameElectronWindowIsNotAMove() {
        var slack = field(app: "com.tinyspeck.slackmacgap", pid: 640)
        slack.electron = true
        slack.element = FocusElement(raw: AXUIElementCreateApplication(641))
        slack.window = "general (Channel) - Acme - Slack"
        let busy = FocusSnapshot(app: "com.tinyspeck.slackmacgap", pid: 640, electron: true, window: "general (Channel) - Acme - Slack", stalled: true)
        #expect(slack.target.change(to: busy.target) == .same)
        #expect(InsertPlanner.plan(busy, trusted: true, expected: slack.target) == .paste)

        var gone = busy
        gone.stalled = false
        gone.window = nil
        #expect(slack.target.change(to: gone.target) == .moved)
        #expect(InsertPlanner.plan(gone, trusted: true, expected: slack.target) == .keepReady(.moved))
        var lost = busy
        lost.stalled = false
        #expect(slack.target.change(to: lost.target) == .moved)

        var elsewhere = busy
        elsewhere.pid = 777
        #expect(InsertPlanner.plan(elsewhere, trusted: true, expected: slack.target) == .keepReady(.moved))
        var secure = busy
        secure.secureInput = true
        #expect(InsertPlanner.plan(secure, trusted: true, expected: slack.target) == .keepReady(.secureInput))

        let board = BoardFake()
        let focus = FocusFake(busy)
        let inserter = TextInserter(focus: focus, board: board)
        let later = LaterFake()
        later.attach(inserter)
        var outcome: TextInserter.Outcome?
        inserter.insert("On my way.", expecting: slack.target) { outcome = $0 }
        #expect(board.pastes == 1 && board.offered)
        board.appReads()
        #expect(outcome == .pasted(kept: false))
        later.advance(PasteClock.soonestSlow + 0.01)
        #expect(board.text == "the user's own copy")
    }

    @Test func inElectronAppsTheTextIsPastedOnlyWhenTheWindowTitleIsTheSame() {
        var slack = field(app: "com.tinyspeck.slackmacgap", pid: 640)
        slack.electron = true
        slack.element = FocusElement(raw: AXUIElementCreateApplication(641))
        slack.window = "Anna (DM) - Acme - Slack"
        let released = slack.target

        let noTitle = FocusSnapshot(app: "com.tinyspeck.slackmacgap", pid: 640, electron: true, stalled: true, windowStalled: true)
        #expect(noTitle.target.windowStalled)
        #expect(released.change(to: noTitle.target) == .unknown)
        #expect(InsertPlanner.plan(noTitle, trusted: true, expected: released) == .keepReady(.noAnswer))

        let general = FocusSnapshot(app: "com.tinyspeck.slackmacgap", pid: 640, electron: true, window: "general (Channel) - Acme - Slack", stalled: true)
        #expect(released.change(to: general.target) == .moved)
        #expect(InsertPlanner.plan(general, trusted: true, expected: released) == .keepReady(.moved))

        let closed = FocusSnapshot(app: "com.tinyspeck.slackmacgap", pid: 640, electron: true, stalled: true)
        #expect(InsertPlanner.plan(closed, trusted: true, expected: released) == .keepReady(.moved))

        let sameDM = FocusSnapshot(app: "com.tinyspeck.slackmacgap", pid: 640, electron: true, window: "Anna (DM) - Acme - Slack", stalled: true)
        #expect(InsertPlanner.plan(sameDM, trusted: true, expected: released) == .paste)
        var unreadAtRelease = released
        unreadAtRelease.window = nil
        unreadAtRelease.windowStalled = true
        #expect(unreadAtRelease.change(to: sameDM.target) == .unknown)
        #expect(InsertPlanner.plan(sameDM, trusted: true, expected: unreadAtRelease) == .keepReady(.noAnswer))

        let untitled = FocusSnapshot(app: "com.figma.Desktop", role: "AXGroup", pid: 660, electron: true)
        #expect(untitled.target.change(to: untitled.target) == .same)
        #expect(InsertPlanner.plan(untitled, trusted: true, expected: untitled.target) == .paste)
        #expect(InsertPlanner.plan(noTitle, trusted: true, expected: FocusTarget(pid: 640)) == .paste)
        var notes = field(pid: 650)
        notes.windowStalled = true
        #expect(field(pid: 650).target.change(to: notes.target) == .same)
        var elsewhere = noTitle
        elsewhere.pid = 777
        #expect(InsertPlanner.plan(elsewhere, trusted: true, expected: released) == .keepReady(.moved))

        let board = BoardFake()
        let focus = FocusFake(noTitle)
        #expect(run(TextInserter(focus: focus, board: board), "On my way.", expecting: released) == .copied(.noAnswer))
        #expect(board.pastes == 0 && !board.offered && focus.woke.isEmpty)
        #expect(board.text == "On my way.")
        #expect(Dictation.copiedMessage(.noAnswer) == Dictation.copiedMessage(.nothingFocused))
    }

    @Test func onlyTextGoingIntoAnElectronAppTurnsOnItsAccessibility() {
        var canvas = FocusSnapshot(app: "com.figma.Desktop", role: "AXGroup", pid: 660, electron: true)
        #expect(InsertPlanner.wakes(canvas, plan: .paste))
        #expect(!InsertPlanner.wakes(canvas, plan: .keepReady(.moved)))
        #expect(!InsertPlanner.wakes(canvas, plan: .keepReady(.secureInput)))
        #expect(!InsertPlanner.wakes(canvas, plan: .refuse))
        #expect(!InsertPlanner.wakes(nil, plan: .paste))
        var field = canvas
        field.role = "AXTextArea"
        #expect(!InsertPlanner.wakes(field, plan: .paste))
        var code = canvas
        code.editor = true
        #expect(!InsertPlanner.wakes(code, plan: .paste))
        #expect(!InsertPlanner.wakes(FocusSnapshot(app: "com.apple.Notes", role: "AXGroup", pid: 661), plan: .paste))

        let focus = FocusFake(canvas)
        let board = BoardFake()
        let inserter = TextInserter(focus: focus, board: board)
        let later = LaterFake()
        later.attach(inserter)
        var outcome: TextInserter.Outcome?
        inserter.insert("Hello.") { outcome = $0 }
        #expect(board.pastes == 1 && focus.woke.isEmpty)
        board.appReads()
        #expect(outcome == .pasted(kept: false))
        #expect(focus.woke == [660])
        let ignored = FocusFake(canvas)
        #expect(run(TextInserter(focus: ignored, board: BoardFake()), "Hello.") == .copied(.notTaken))
        #expect(ignored.woke.isEmpty)
        let moved = FocusFake(canvas)
        _ = run(TextInserter(focus: moved, board: BoardFake()), "Hello.", expecting: FocusTarget(pid: 999))
        #expect(moved.woke.isEmpty)
        canvas.secureInput = true
        let secure = FocusFake(canvas)
        _ = run(TextInserter(focus: secure, board: BoardFake()), "Hello.")
        #expect(secure.woke.isEmpty)
    }

    @Test func anElectronAppThatDoesNotAnswerInTimeIsAskedAgainLater() {
        let pid: pid_t = 99_101
        var calls = 0
        #expect(ElectronAccess.needed(pid))
        let timedOut = ElectronAccess.turnOn(pid, using: { _ in calls += 1; return .cannotComplete })
        #expect(!timedOut)
        #expect(ElectronAccess.needed(pid))
        let answered = ElectronAccess.turnOn(pid, using: { _ in calls += 1; return .success })
        #expect(answered)
        #expect(!ElectronAccess.needed(pid))
        let again = ElectronAccess.turnOn(pid, using: { _ in calls += 1; return .success })
        #expect(!again)
        #expect(calls == 2)

        let old: pid_t = 99_102
        let unsupported = ElectronAccess.turnOn(old, using: { _ in .attributeUnsupported })
        #expect(!unsupported)
        #expect(!ElectronAccess.needed(old))
    }

    @Test func remoteDesktopsAndVirtualMachinesGetAPlainCopy() {
        let rdp = FocusSnapshot(app: "com.microsoft.rdc.macos", role: "AXGroup", pid: 801)
        let board = BoardFake()
        #expect(run(TextInserter(focus: FocusFake(rdp), board: board), "Deploy at five.") == .copied(.remote))
        #expect(board.text == "Deploy at five.")
        #expect(!board.offered && board.pastes == 0 && board.saves == 0)
        #expect(InsertPlanner.isRemote("com.parallels.desktop.console"))
        #expect(InsertPlanner.isRemote("com.vmware.fusion"))
        #expect(!InsertPlanner.isRemote("com.apple.Notes"))
        for app in ["tv.parsec.www", "com.carriez.rustdesk", "com.splashtop.stb.macosx", "com.splashtop.stp.macosx", "com.apple.RemoteDesktop",
                    "com.nomachine.nxdock", "com.google.Chrome.app.cmkncekebbebpfilplodngbpllndjkfo"] {
            #expect(InsertPlanner.isRemote(app), "\(app)")
        }
        var tab = webField()
        tab.page = "remotedesktop.google.com"
        #expect(InsertPlanner.plan(tab, trusted: true) == .keepReady(.remote))
        tab.page = "docs.google.com"
        #expect(InsertPlanner.plan(tab, trusted: true) == .paste)
    }

    @Test func anEarlyReaderDoesNotBringTheClipboardBackBeforeTheAppTypedIt() {
        let board = BoardFake()
        let focus = FocusFake(webField())
        let inserter = TextInserter(focus: focus, board: board)
        let later = LaterFake()
        later.attach(inserter)
        var outcome: TextInserter.Outcome?
        inserter.insert("Guten Morgen.") { outcome = $0 }
        later.advance(0.02)
        board.appReads()
        #expect(outcome == .pasted(kept: false))
        later.advance(PasteClock.soonestSlow + 0.2)
        #expect(board.text == " Guten Morgen.")
        focus.pasted(" Guten Morgen.")
        later.advance(PasteClock.recheck + 0.01)
        #expect(board.text == "the user's own copy")
    }

    @Test func aFieldThatNeverShowsTheTextStillGetsTheClipboardBackAtTheLimit() {
        let board = BoardFake()
        let inserter = TextInserter(focus: FocusFake(pasteOnly()), board: board)
        let later = LaterFake()
        later.attach(inserter)
        inserter.insert("Bonjour.") { _ in }
        board.appReads()
        later.advance(PasteClock.limit - 0.05)
        #expect(board.text == " Bonjour.")
        later.advance(0.2)
        #expect(board.text == "the user's own copy")
        #expect(later.waiting == 0)
    }

    @Test func aFieldThatEmptiesItselfGetsTheClipboardBackAtTheOldTime() {
        var docs = webField()
        docs.length = 0
        docs.selection = NSRange(location: 0, length: 0)
        docs.before = nil
        let board = BoardFake()
        let inserter = TextInserter(focus: FocusFake(docs), board: board)
        let later = LaterFake()
        later.attach(inserter)
        inserter.insert("Here is the link:") { _ in }
        later.advance(0.05)
        board.appReads()
        later.advance(PasteClock.soonestSlow - 0.1)
        #expect(board.text == "Here is the link:")
        later.advance(0.1)
        #expect(board.text == "the user's own copy")
        later.advance(PasteClock.limitSlow)
        #expect(later.waiting == 0)
    }

    @Test func anAppThatStopsAnsweringIsNotAskedAgainAndAgain() {
        let board = BoardFake()
        let focus = FocusFake(pasteOnly())
        let inserter = TextInserter(focus: focus, board: board)
        let later = LaterFake()
        later.attach(inserter)
        inserter.insert("Bonjour.") { _ in }
        board.appReads()
        focus.stalls = true
        later.advance(PasteClock.soonest + 0.01)
        #expect(focus.measures == 1)
        #expect(board.text == "the user's own copy")
        later.advance(PasteClock.limit)
        #expect(focus.measures == 1)
    }

    @Test func theFieldIsCheckedEveryQuarterSecondAtMost() {
        let board = BoardFake()
        let focus = FocusFake(pasteOnly())
        let inserter = TextInserter(focus: focus, board: board)
        let later = LaterFake()
        later.attach(inserter)
        inserter.insert("Bonjour.") { _ in }
        board.appReads()
        later.advance(PasteClock.limit + PasteClock.recheck)
        #expect(PasteClock.recheck >= 0.25)
        #expect(focus.measures <= Int((PasteClock.limit - PasteClock.soonest) / PasteClock.recheck) + 2)
        #expect(board.text == "the user's own copy")
    }

    @Test func anEditorThatTypesThroughAHiddenInputIsNotWaitedFor() {
        var code = FocusSnapshot(app: "com.microsoft.VSCode", role: "AXTextArea", canSetSelectedText: true, length: 40,
                                 selection: NSRange(location: 3, length: 0), before: "a", inWeb: true, pid: 660, electron: true, editor: true)
        code.window = "main.swift — tembr"
        let board = BoardFake()
        let focus = FocusFake(code)
        let inserter = TextInserter(focus: focus, board: board)
        let later = LaterFake()
        later.attach(inserter)
        inserter.insert("let answer = 42") { _ in }
        later.advance(0.05)
        board.appReads()
        later.advance(PasteClock.soonestSlow)
        #expect(focus.measures == 0)
        #expect(board.text == "the user's own copy")

        var docs = webField()
        docs.page = "docs.google.com"
        #expect(docs.hiddenInput && !webField().hiddenInput)
        let docsBoard = BoardFake()
        let docsFocus = FocusFake(docs)
        let docsInserter = TextInserter(focus: docsFocus, board: docsBoard)
        let docsLater = LaterFake()
        docsLater.attach(docsInserter)
        docsInserter.insert("Here is the link:") { _ in }
        docsLater.advance(0.05)
        docsBoard.appReads()
        docsLater.advance(PasteClock.soonestSlow)
        #expect(docsFocus.measures == 0)
        #expect(docsBoard.text == "the user's own copy")
    }

    @Test func turningOffDuringTheTypingCheckStopsThePasteFallback() {
        let focus = FocusFake(field())
        focus.applies = false
        let board = BoardFake()
        let inserter = TextInserter(focus: focus, board: board)
        let later = LaterFake()
        later.attach(inserter)
        var outcome: TextInserter.Outcome?
        inserter.insert("Merci.") { outcome = $0 }
        inserter.forget()
        later.advance(1)
        #expect(outcome == nil)
        #expect(board.pastes == 0)
        #expect(board.text == "the user's own copy")
    }

    @Test func forgettingAPendingPasteGivesTheClipboardBack() {
        let board = BoardFake()
        let inserter = TextInserter(focus: FocusFake(pasteOnly()), board: board)
        let later = LaterFake()
        later.attach(inserter)
        inserter.insert("Hola.") { _ in }
        #expect(board.text == " Hola.")
        inserter.forget()
        #expect(board.text == "the user's own copy")
        #expect(board.forgot == 1)
        let unread = BoardFake()
        unread.reading = .wouldAsk
        let second = TextInserter(focus: FocusFake(pasteOnly()), board: unread)
        let secondLater = LaterFake()
        secondLater.attach(second)
        second.insert("Hola.") { _ in }
        second.forget()
        #expect(unread.text == " Hola.")
        #expect(!unread.offered)
    }

    @Test func aRefusedAccessibilityCallFallsBackToPaste() {
        let focus = FocusFake(field())
        focus.accepts = false
        let board = BoardFake()
        let inserter = TextInserter(focus: focus, board: board)
        let later = LaterFake()
        later.attach(inserter)
        var outcome: TextInserter.Outcome?
        inserter.insert("Danke.") { outcome = $0 }
        board.appReads()
        #expect(outcome == .pasted(kept: false))
        #expect(board.pastes == 1)
    }

    @Test func passwordFieldsGetNothingAndThePasteboardStaysAsItWas() {
        var f = field()
        f.subrole = "AXSecureTextField"
        let focus = FocusFake(f)
        let board = BoardFake()
        #expect(run(TextInserter(focus: focus, board: board), "hunter2") == .refused)
        #expect(focus.typed.isEmpty)
        #expect(board.pastes == 0)
        #expect(board.text == "the user's own copy")
    }

    @Test func secureTypingElsewhereCopiesTheText() {
        var f = field()
        f.secureInput = true
        let focus = FocusFake(f)
        let board = BoardFake()
        #expect(run(TextInserter(focus: focus, board: board), "See you at 5.") == .copied(.secureInput))
        #expect(focus.typed.isEmpty && board.pastes == 0)
        #expect(board.text == "See you at 5.")
    }

    @Test func withNothingFocusedTheTextIsCopiedAndStays() {
        let board = BoardFake()
        #expect(run(TextInserter(focus: FocusFake(nil), board: board), "Спасибо.") == .copied(.nothingFocused))
        #expect(board.text == "Спасибо.")
        #expect(!board.offered)
        #expect(board.pastes == 0)
    }

    @Test func withoutPermissionTheTextIsCopied() {
        let focus = FocusFake(field())
        focus.trusted = false
        let board = BoardFake()
        #expect(run(TextInserter(focus: focus, board: board), "Teşekkürler.") == .copied(.noPermission))
        #expect(board.text == "Teşekkürler.")
        #expect(focus.typed.isEmpty)
    }

    @Test func whenPastingIsBlockedTheTextStaysCopied() {
        var f = field()
        f.canSetSelectedText = false
        let board = BoardFake()
        board.canPaste = false
        #expect(run(TextInserter(focus: FocusFake(f), board: board), "Obrigado.") == .copied(.noPermission))
        #expect(board.text == " Obrigado.")
        #expect(!board.offered)
    }

    @Test func browsersAndElectronAppsGetMoreTime() {
        #expect(webField().slowPaste)
        #expect(FocusSnapshot(app: "com.apple.Safari").slowPaste)
        var electron = field(app: "com.tinyspeck.slackmacgap")
        #expect(!electron.slowPaste)
        electron.electron = true
        #expect(electron.slowPaste)
        #expect(!field().slowPaste)
    }

    @Test func messagesForCopiedTextSayWhatToDo() {
        for reason in [InsertPlan.KeepReason.noPermission, .nothingFocused, .notText, .moved, .noAnswer, .secureInput, .notTaken, .heldTooLong, .remote,
                       .notFront] {
            #expect(Dictation.copiedMessage(reason).contains("⌘V"))
            #expect(Dictation.copiedMessage(reason).count <= 120)
        }
        #expect(Dictation.copiedMessage(.noPermission).contains(PermissionPane.accessibility))
    }

    @Test func clipboardManagersAreToldToSkipOurCopy() {
        let names = SystemPasteboard.markers.map(\.rawValue)
        #expect(names.contains("org.nspasteboard.TransientType"))
        #expect(names.contains("org.nspasteboard.ConcealedType"))
        #expect(SystemPasteboard.concealed.rawValue == PasteClock.concealed)
    }
}

@Suite struct DictationTranslationTests {
    @Test func theRequestAsksForTheChosenLanguageOnly() throws {
        let request = DictationTranslation.request("Salam, necəsən?", to: "en", key: "test-key")
        #expect(request.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "test-key")
        let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
        let instruction = String(decoding: try JSONSerialization.data(withJSONObject: body["systemInstruction"] ?? [:]), as: UTF8.self)
        #expect(instruction.contains("into English"))
        #expect(instruction.contains("Keep names"))
        #expect(instruction.contains("never answer it"))
        let contents = try #require(body["contents"] as? [[String: Any]])
        let parts = try #require(contents.first?["parts"] as? [[String: Any]])
        #expect(parts.first?["text"] as? String == "<dictation>\nSalam, necəsən?\n</dictation>")
        let config = try #require(body["generationConfig"] as? [String: Any])
        #expect(config["temperature"] as? Int == 0)
        #expect((config["thinkingConfig"] as? [String: Any])?["thinkingLevel"] as? String == "minimal")
        #expect(config["maxOutputTokens"] as? Int == 256)
        #expect(DictationTranslation.outputLimit(String(repeating: "a", count: 1_000)) == 2_000)
        #expect(request.timeoutInterval < DictationTranslation.deadline)
        #expect(DictationTranslation.instruction(to: "ja").contains("into Japanese"))
    }

    @Test func theAnswerIsReadWithoutQuotesOrThoughts() {
        func parse(_ json: String) -> String? { DictationTranslation.parse(Data(json.utf8)) }
        #expect(parse(#"{"candidates":[{"content":{"parts":[{"text":"Tell Claude Code to check the tests first."}]}}]}"#)
                == "Tell Claude Code to check the tests first.")
        #expect(parse(#"{"candidates":[{"content":{"parts":[{"text":"plan","thought":true},{"text":" \"Добрый вечер.\" "}]}}]}"#) == "Добрый вечер.")
        #expect(parse(#"{"candidates":[{"content":{"parts":[{"text":"  "}]}}]}"#) == nil)
        #expect(parse(#"{"error":{"code":503}}"#) == nil)
        #expect(parse(#"{"candidates":[{"content":{"parts":[{"text":"<dictation>\nWhat is the capital of France?\n</dictation>"}]}}]}"#)
                == "What is the capital of France?")
        #expect(DictationTranslation.unquoted(#""a" and "b""#) == #""a" and "b""#)
        let cut = #"{"candidates":[{"finishReason":"MAX_TOKENS","content":{"parts":[{"text":"Hello hello hello"}]}}]}"#
        #expect(parse(cut) == nil)
        #expect(DictationTranslation.cutOff(Data(cut.utf8)))
    }
}

@Suite struct DictationAudioTests {
    private func wav(rate: UInt32 = 16_000, channels: UInt16 = 1, samples: [Int16]) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + samples.count * 2 + 10)); d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(channels); u32(rate); u32(rate * 2); u16(2); u16(16)
        d.append(contentsOf: Array("LIST".utf8)); u32(1); d.append(contentsOf: [0, 0])
        d.append(contentsOf: Array("data".utf8)); u32(UInt32(samples.count * 2))
        for s in samples { withUnsafeBytes(of: s.littleEndian) { d.append(contentsOf: $0) } }
        return d
    }

    @Test func recordingsAreReadAsPlainSamples() {
        #expect(DictationAudio.pcm16(wav: wav(samples: [1, -2, 300])) == Data([1, 0, 0xFE, 0xFF, 0x2C, 0x01]))
        #expect(DictationAudio.pcm16(wav: wav(rate: 48_000, samples: [1])) == nil)
        #expect(DictationAudio.pcm16(wav: wav(channels: 2, samples: [1, 2])) == nil)
        #expect(DictationAudio.pcm16(wav: Data("not a wave file".utf8)) == nil)
    }
}

@MainActor
@Suite struct DictationSettingsTests {
    func defaults() -> UserDefaults {
        let name = "dictation-tests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func dictationStartsOffWithAKeyApartFromTheTalkKey() {
        let s = DictationSettings(defaults: defaults(), talkKey: .rightOption)
        #expect(!s.enabled)
        #expect(s.key == DictationKeys.fn)
        #expect(DictationSettings(defaults: defaults(), talkKey: DictationKeys.fn).key == Shortcut(keyCode: kVK_RightCommand, modifiers: 0))
        #expect(s.mode == .smart)
        #expect(s.language.isEmpty && s.writeIn.isEmpty)
        #expect(s.sounds)
        #expect(s.spokenName == nil && s.writeInName == nil)
    }

    @Test func choicesAreKept() {
        let store = defaults()
        let s = DictationSettings(defaults: store, talkKey: .rightOption)
        s.enabled = true
        s.key = Shortcut(keyCode: kVK_Space, modifiers: controlKey | shiftKey)
        s.exactWords = true
        s.language = "hi-IN"
        s.writeIn = "ru"
        s.sounds = false
        let again = DictationSettings(defaults: store, talkKey: .rightOption)
        #expect(again.enabled)
        #expect(again.key == Shortcut(keyCode: kVK_Space, modifiers: controlKey | shiftKey))
        #expect(again.mode == .exact)
        #expect(again.setup(terms: ["Tembr"]).languages == ["hi-IN", "en-US"])
        #expect(again.writeInName == "Russian")
        #expect(!again.sounds)
    }
}

extension DictationSettingsTests {
    @Test func iSpeakFollowsTheTalkLanguageUntilAChoiceIsMade() {
        let store = defaults()
        let s = DictationSettings(defaults: store, talkKey: .rightOption)
        s.adoptTalkLanguage("az-AZ")
        #expect(s.language == "az-AZ")
        #expect(store.object(forKey: "dictationLanguage") == nil)
        s.adoptTalkLanguage("ru-RU")
        #expect(s.language == "ru-RU")
        s.adoptTalkLanguage("xx-XX")
        #expect(s.language == "ru-RU")
        s.language = ""
        s.adoptTalkLanguage("tr-TR")
        #expect(s.language.isEmpty)
        #expect(DictationSettings(defaults: store, talkKey: .rightOption).language.isEmpty)
    }
}

@Suite struct DictationMacTests {
    @Test func thePermissionIsNamedTheWayThisMacNamesIt() {
        #expect(PermissionPane.accessibility(major: 26, minor: 4) == "Accessibility")
        #expect(PermissionPane.accessibility(major: 27, minor: 2) == "Device Control and Data Access")
        #expect(PermissionPane.accessibility(major: 27, minor: 3) == "System & App Protection Override")
        #expect(PermissionPane.accessibility(major: 28, minor: 0) == "System & App Protection Override")
    }

    @Test func everyProblemSaysWhatToDo() {
        for issue in [DictationIssue.noKey, .micDenied, .accessibility, .keyPermission, .keyTaken, .relaunch] {
            #expect(!issue.title.isEmpty && !issue.detail.isEmpty && !issue.fix.isEmpty)
        }
        #expect(DictationIssue.accessibility.detail.contains(PermissionPane.accessibility))
        #expect(DictationIssue.accessibility.detail.contains("copied"))
    }

    @Test func theFnHintShowsUnlessFnDoesNothing() {
        #expect(!FnKey.hasSystemAction(0))
        #expect(FnKey.hasSystemAction(1))
        #expect(FnKey.hasSystemAction(3))
        #expect(FnKey.hasSystemAction(nil))
    }

    @Test func dictationNeverRecordsFromAVirtualMicrophone() {
        let blackHole = OutputDevice(id: 7, uid: "BlackHole2ch_UID", name: "BlackHole 2ch")
        let usb = OutputDevice(id: 8, uid: "usb", name: "USB Microphone")
        let mac = OutputDevice(id: 9, uid: "builtin", name: "MacBook Pro Microphone")
        let builtIn: (OutputDevice) -> Bool = { $0.id == 9 }
        #expect(DictationMicChoice.pick(chosen: usb, inputs: [blackHole, usb, mac], builtIn: builtIn) == usb)
        #expect(DictationMicChoice.pick(chosen: blackHole, inputs: [blackHole, usb, mac], builtIn: builtIn) == mac)
        #expect(DictationMicChoice.pick(chosen: nil, inputs: [blackHole, usb], builtIn: builtIn) == usb)
        #expect(DictationMicChoice.pick(chosen: blackHole, inputs: [blackHole], builtIn: builtIn) == nil)
        let cable = OutputDevice(id: 10, uid: "vb-cable", name: "VB-Cable")
        let virtual: (OutputDevice) -> Bool = { $0.id == 10 }
        #expect(DictationMicChoice.pick(chosen: nil, inputs: [cable, usb], builtIn: builtIn, virtual: virtual) == usb)
        #expect(DictationMicChoice.pick(chosen: nil, inputs: [cable], builtIn: builtIn, virtual: virtual) == nil)
        #expect(DictationMicChoice.pick(chosen: cable, inputs: [cable, usb], builtIn: builtIn, virtual: virtual) == cable)
    }

    @MainActor @Test func theTapHintShowsAtMostTwiceADay() {
        let name = "dictation-taps-\(UUID().uuidString)"
        let store = UserDefaults(suiteName: name)!
        defer { store.removePersistentDomain(forName: name) }
        let day = Date(timeIntervalSince1970: 1_798_000_000)
        #expect(TapHint.take(store, now: day))
        #expect(TapHint.take(store, now: day))
        #expect(!TapHint.take(store, now: day))
        #expect(TapHint.take(store, now: day.addingTimeInterval(86_400)))
    }
}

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
        #expect(InsertPlanner.plan(g, trusted: true) == .refuse)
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
private final class FakeFocus: FocusSource {
    var trusted = true
    var focused: FocusSnapshot?
    var accepts = true
    var applies = true
    var typed: [String] = []
    private var length: Int?
    private var selection: NSRange?

    init(_ focused: FocusSnapshot?) {
        self.focused = focused
        length = focused?.length
        selection = focused?.selection
    }

    func snapshot() -> FocusSnapshot? { focused }

    func setSelectedText(_ text: String) -> Bool {
        guard accepts else { return false }
        typed.append(text)
        if applies, let l = length, let s = selection {
            length = l - s.length + (text as NSString).length
            selection = NSRange(location: s.location + (text as NSString).length, length: 0)
        }
        return true
    }

    func measure() -> (length: Int?, selection: NSRange?) { (length, selection) }
}

@MainActor
private final class FakeBoard: PasteTarget {
    var items: [[String: Data]] = [["public.utf8-plain-text": Data("the user's own copy".utf8)]]
    var changeCount = 1
    var transient = false
    var pastes = 0
    var canPaste = true

    func save() -> [[String: Data]] { items }

    func put(_ text: String, transient: Bool) -> Int {
        items = [["public.utf8-plain-text": Data(text.utf8)]]
        self.transient = transient
        changeCount += 1
        return changeCount
    }

    func restore(_ saved: [[String: Data]]) {
        items = saved
        changeCount += 1
    }

    func pressPaste() -> Bool {
        guard canPaste else { return false }
        pastes += 1
        return true
    }

    var text: String { String(decoding: items.first?["public.utf8-plain-text"] ?? Data(), as: UTF8.self) }
}

@MainActor
@Suite struct DictationInsertTests {
    private func field() -> FocusSnapshot {
        FocusSnapshot(app: "com.apple.Notes", role: "AXTextArea", canSetSelectedText: true, length: 5,
                      selection: NSRange(location: 5, length: 0), before: "o")
    }

    private func run(_ inserter: TextInserter, _ text: String) -> TextInserter.Outcome? {
        var outcome: TextInserter.Outcome?
        inserter.later = { _, work in work() }
        inserter.insert(text) { outcome = $0 }
        return outcome
    }

    @Test func accessibilityTypesWithASpaceAfterAWord() {
        let focus = FakeFocus(field())
        let board = FakeBoard()
        #expect(run(TextInserter(focus: focus, board: board), "Ciao a tutti.") == .typed)
        #expect(focus.typed == [" Ciao a tutti."])
        #expect(board.pastes == 0)
        #expect(board.text == "the user's own copy")
    }

    @Test func whenTheAppIgnoresTheTextItIsPastedAndTheCopyComesBack() {
        let focus = FakeFocus(field())
        focus.applies = false
        let board = FakeBoard()
        let inserter = TextInserter(focus: focus, board: board)
        var restore: (() -> Void)?
        inserter.later = { delay, work in if delay == TextInserter.restoreAfter { restore = work } else { work() } }
        var outcome: TextInserter.Outcome?
        inserter.insert("Merci beaucoup.") { outcome = $0 }
        #expect(outcome == .pasted)
        #expect(board.pastes == 1)
        #expect(board.text == " Merci beaucoup.")
        #expect(board.transient)
        restore?()
        #expect(board.text == "the user's own copy")
    }

    @Test func aRefusedAccessibilityCallFallsBackToPaste() {
        let focus = FakeFocus(field())
        focus.accepts = false
        let board = FakeBoard()
        #expect(run(TextInserter(focus: focus, board: board), "Danke.") == .pasted)
        #expect(board.pastes == 1)
        #expect(board.text == "the user's own copy")
    }

    @Test func aNewCopyByTheUserIsNotOverwritten() {
        var f = field()
        f.canSetSelectedText = false
        let board = FakeBoard()
        let inserter = TextInserter(focus: FakeFocus(f), board: board)
        var restore: (() -> Void)?
        inserter.later = { _, work in restore = work }
        inserter.insert("Gracias.") { _ in }
        _ = board.put("copied by the user meanwhile", transient: false)
        restore?()
        #expect(board.text == "copied by the user meanwhile")
    }

    @Test func passwordFieldsGetNothingAndThePasteboardStaysAsItWas() {
        var f = field()
        f.subrole = "AXSecureTextField"
        let focus = FakeFocus(f)
        let board = FakeBoard()
        #expect(run(TextInserter(focus: focus, board: board), "hunter2") == .refused)
        #expect(focus.typed.isEmpty)
        #expect(board.pastes == 0)
        #expect(board.text == "the user's own copy")
    }

    @Test func withNothingFocusedTheTextIsCopiedAndStays() {
        let board = FakeBoard()
        #expect(run(TextInserter(focus: FakeFocus(nil), board: board), "Спасибо.") == .copied(.nothingFocused))
        #expect(board.text == "Спасибо.")
        #expect(!board.transient)
        #expect(board.pastes == 0)
    }

    @Test func withoutPermissionTheTextIsCopied() {
        let focus = FakeFocus(field())
        focus.trusted = false
        let board = FakeBoard()
        #expect(run(TextInserter(focus: focus, board: board), "Teşekkürler.") == .copied(.noPermission))
        #expect(board.text == "Teşekkürler.")
        #expect(focus.typed.isEmpty)
    }

    @Test func whenPastingIsBlockedTheTextStaysCopied() {
        var f = field()
        f.canSetSelectedText = false
        let board = FakeBoard()
        board.canPaste = false
        #expect(run(TextInserter(focus: FakeFocus(f), board: board), "Obrigado.") == .copied(.noPermission))
        #expect(board.text == " Obrigado.")
    }

    @Test func messagesForCopiedTextSayWhatToDo() {
        #expect(Dictation.copiedMessage(.nothingFocused).contains("⌘V"))
        #expect(Dictation.copiedMessage(.noPermission).contains(PermissionPane.accessibility))
    }

    @Test func clipboardManagersAreToldToSkipOurCopy() {
        let names = SystemPasteboard.markers.map(\.rawValue)
        #expect(names.contains("org.nspasteboard.TransientType"))
        #expect(names.contains("org.nspasteboard.ConcealedType"))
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
        let contents = try #require(body["contents"] as? [[String: Any]])
        let parts = try #require(contents.first?["parts"] as? [[String: Any]])
        #expect(parts.first?["text"] as? String == "Salam, necəsən?")
        #expect((body["generationConfig"] as? [String: Any])?["temperature"] as? Int == 0)
        #expect(DictationTranslation.instruction(to: "ja").contains("into Japanese"))
    }

    @Test func theAnswerIsReadWithoutQuotesOrThoughts() {
        func parse(_ json: String) -> String? { DictationTranslation.parse(Data(json.utf8)) }
        #expect(parse(#"{"candidates":[{"content":{"parts":[{"text":"Tell Claude Code to check the tests first."}]}}]}"#)
                == "Tell Claude Code to check the tests first.")
        #expect(parse(#"{"candidates":[{"content":{"parts":[{"text":"plan","thought":true},{"text":" \"Добрый вечер.\" "}]}}]}"#) == "Добрый вечер.")
        #expect(parse(#"{"candidates":[{"content":{"parts":[{"text":"  "}]}}]}"#) == nil)
        #expect(parse(#"{"error":{"code":503}}"#) == nil)
        #expect(DictationTranslation.unquoted(#""a" and "b""#) == #""a" and "b""#)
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
    private func defaults() -> UserDefaults {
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

@Suite struct DictationMacTests {
    @Test func thePermissionIsNamedTheWayThisMacNamesIt() {
        #expect(PermissionPane.accessibility(major: 26, minor: 4) == "Accessibility")
        #expect(PermissionPane.accessibility(major: 27, minor: 2) == "Device Control and Data Access")
        #expect(PermissionPane.accessibility(major: 27, minor: 3) == "System & App Protection Override")
        #expect(PermissionPane.accessibility(major: 28, minor: 0) == "System & App Protection Override")
    }

    @Test func everyProblemSaysWhatToDo() {
        for issue in [DictationIssue.noKey, .micDenied, .accessibility, .keyPermission, .keyTaken] {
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

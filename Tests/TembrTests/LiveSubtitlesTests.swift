import AVFoundation
import Foundation
import Testing
@testable import Tembr

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var t = 100.0
    var now: Double { lock.withLock { t } }
    func pass(_ seconds: Double) { lock.withLock { t += seconds } }
}

private final class FakeLink: LiveLink, @unchecked Sendable {
    private let lock = NSLock()
    private var seconds = 0.0
    private var shut = false
    let plain: Bool
    let onEvent: @MainActor (LiveInterpreter.Event) -> Void
    init(_ plain: Bool, _ onEvent: @escaping @MainActor (LiveInterpreter.Event) -> Void) { (self.plain, self.onEvent) = (plain, onEvent) }
    func append(_ buffer: AVAudioPCMBuffer) { lock.withLock { seconds += Double(buffer.frameLength) / 16_000 } }
    func close() { lock.withLock { shut = true } }
    var sent: Double { lock.withLock { seconds } }
    var closed: Bool { lock.withLock { shut } }
}

private final class Links: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [FakeLink] = []
    func open(_ plain: Bool, _ onEvent: @escaping @MainActor (LiveInterpreter.Event) -> Void) -> LiveLink {
        let link = FakeLink(plain, onEvent)
        lock.withLock { all.append(link) }
        return link
    }
    var list: [FakeLink] { lock.withLock { all } }
}

@MainActor
private struct Rig {
    let clock = Clock(), links = Links(), stream: LiveSubtitles

    init() {
        let clock = clock, links = links
        stream = LiveSubtitles(now: { clock.now }, open: { links.open($0, $1) })
    }

    func play(_ seconds: Double, loud: Bool, answering: Bool = true) async {
        for i in 0..<Int((seconds * 10).rounded()) {
            clock.pass(0.1)
            stream.append(Self.tenth(loud: loud))
            if answering, i % 10 == 9 {
                await settle()
                links.list.last?.onEvent(.voice(Data()))
            }
        }
        await settle()
    }

    func send(_ events: LiveInterpreter.Event...) async {
        events.forEach { links.list.last?.onEvent($0) }
        await settle()
    }

    func settle() async { try? await stream.finalize(through: 0) }

    static func tenth(loud: Bool) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false)!
        let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1_600)!
        b.frameLength = 1_600
        for i in 0..<1_600 { b.int16ChannelData![0][i] = loud ? Int16(4_000 * sin(Double(i) / 8)) : 0 }
        return b
    }
}

@MainActor
private func pieces(_ stream: LiveSubtitles) -> Task<(final: [Recognition.Piece], drafts: [Recognition.Piece], error: Error?), Never> {
    Task {
        var final: [Recognition.Piece] = [], drafts: [Recognition.Piece] = []
        do {
            for try await p in stream.results { if p.isFinal { final.append(p) } else { drafts.append(p) } }
            return (final, drafts, nil)
        } catch {
            return (final, drafts, error)
        }
    }
}

@MainActor
@Suite struct LiveSubtitlesTests {
    @Test func onlySpeechGoesToGoogle() async {
        let rig = Rig()
        await rig.play(3, loud: false)
        #expect(rig.links.list.count == 1)
        #expect(rig.links.list[0].sent == 0)
        await rig.play(1, loud: true)
        let speech = rig.links.list[0].sent
        #expect(speech >= 1 && speech <= 1.6)
        await rig.play(12, loud: false)
        let withTail = rig.links.list[0].sent
        #expect(withTail > speech + 2 && withTail < speech + 6)
        await rig.play(5, loud: false)
        #expect(rig.links.list[0].sent == withTail)
        await rig.stream.cancel()
        #expect(rig.links.list[0].closed)
    }

    @Test func aSentenceArrivesWithItsTranslation() async {
        let rig = Rig(), all = pieces(rig.stream)
        await rig.play(2, loud: true)
        await rig.send(.language("tr"), .heard("Dün sözleşmeyi bitirdik. Geriye"))
        rig.clock.pass(1.2)
        await rig.send(.said("Yesterday we finished the contract."))
        await rig.stream.finish()
        let out = await all.value
        #expect(out.final.first?.text == "Dün sözleşmeyi bitirdik.")
        #expect(out.final.first?.translation == "Yesterday we finished the contract.")
        #expect(out.final.first?.language == "tr")
        #expect(out.final.last?.text == "Geriye")
        #expect(out.drafts.first?.text == "Dün sözleşmeyi bitirdik. Geriye")
        #expect(out.error == nil)
    }

    @Test func aPauseEndsTheLine() async {
        let rig = Rig(), all = pieces(rig.stream)
        await rig.play(1, loud: true)
        await rig.send(.heard("नमस्ते साथियों"), .said("Hello friends"))
        await rig.play(3, loud: false)
        await rig.stream.cancel()
        let out = await all.value
        #expect(out.final.map(\.text) == ["नमस्ते साथियों"])
        #expect(out.final.first?.translation == "Hello friends")
    }

    @Test func aSessionThatEndsIsReplacedWithoutLosingTheLine() async {
        let rig = Rig(), all = pieces(rig.stream)
        await rig.settle()
        rig.clock.pass(11)
        await rig.send(.leaving)
        #expect(rig.links.list.count == 2)
        #expect(rig.links.list[0].closed)
        await rig.play(1, loud: true)
        await rig.send(.heard("Merhaba"), .leaving)
        #expect(rig.links.list.count == 2)
        await rig.play(31, loud: true)
        #expect(rig.links.list.count == 3)
        await rig.stream.cancel()
        let out = await all.value
        #expect(out.final.map(\.text) == ["Merhaba"])
    }

    @Test func aQuietDisconnectWaitsForTheNextWords() async {
        let rig = Rig(), all = pieces(rig.stream)
        await rig.settle()
        await rig.send(.closed("Session closed due to client inactivity."))
        #expect(rig.links.list.count == 1)
        await rig.play(1, loud: true)
        #expect(rig.links.list.count == 2)
        #expect(rig.links.list[1].sent > 0.9)
        await rig.send(.closed("The network connection was lost."))
        let out = await all.value
        #expect(out.error as? LiveTrouble == .stopped("The network connection was lost."))
    }

    @Test func aRejectedKeyIsToldAtOnce() async {
        let rig = Rig(), all = pieces(rig.stream)
        await rig.settle()
        await rig.send(.closed("API key not valid. Please pass a valid API key."))
        let out = await all.value
        #expect(out.error as? LiveTrouble == .key)
    }

    @Test func speechHeardButNotTranslatedGoesOnWithoutTheHint() async {
        let rig = Rig(), all = pieces(rig.stream)
        await rig.play(2, loud: true)
        await rig.send(.heard("Ayer terminamos la revisión"))
        await rig.play(3, loud: true)
        await rig.send(.heard(" del contrato."))
        #expect(rig.links.list.count == 1)
        await rig.play(1.5, loud: true)
        await rig.send(.heard(" Esta noche"))
        #expect(rig.links.list.map(\.plain) == [false, true])
        #expect(rig.links.list[0].closed)
        #expect(rig.links.list[1].sent >= 6)
        await rig.send(.heard("Ayer terminamos la revisión del contrato."), .said("Yesterday we finished reviewing the contract."))
        await rig.play(5, loud: true)
        await rig.send(.heard(" Esta noche enviaré la nueva versión."))
        #expect(rig.links.list.count == 2)
        await rig.stream.cancel()
        #expect(await all.value.final.map(\.translation) == ["Yesterday we finished reviewing the contract."])
    }

    @Test func aSessionThatStopsAnsweringIsDropped() async {
        let rig = Rig(), all = pieces(rig.stream)
        await rig.play(2, loud: true)
        await rig.send(.heard("Hello there"))
        await rig.play(13, loud: true, answering: false)
        try? await rig.stream.finalize(through: 0)
        try? await Task.sleep(for: .milliseconds(1_200))
        let out = await all.value
        #expect(out.error as? LiveTrouble == .stopped("Google stopped answering."))
        #expect(out.final.map(\.text) == ["Hello there"])
    }

    @Test func aSessionIsNotReplacedTooOften() async {
        let rig = Rig()
        await rig.settle()
        await rig.send(.leaving)
        #expect(rig.links.list.count == 1)
        rig.clock.pass(11)
        try? await Task.sleep(for: .milliseconds(1_200))
        #expect(rig.links.list.count == 2)
        await rig.stream.cancel()
    }

    @Test func troublesSayWhatToDo() {
        #expect(LiveTrouble(reason: "User location is not supported for the API use.") == .region)
        #expect(LiveTrouble(reason: "You exceeded your current quota, please check your plan and billing details.") == .quota)
        #expect(LiveTrouble(reason: "gone") == .stopped("gone"))
        #expect(LiveTrouble.key.retry(attempt: 1) == nil)
        #expect(LiveTrouble.quota.retry(attempt: 1) == 30)
        #expect(LiveTrouble.stopped("").retry(attempt: 1) == 0.5)
        #expect(LiveTrouble.stopped("").retry(attempt: 3) == 4)
        #expect(LiveTrouble.stopped("").retry(attempt: 12) == 30)
    }
}

@Suite struct LiveLinesTests {
    private func lines(_ events: [(at: Double, heard: String, said: String)]) -> [LiveLines.Line] {
        var l = LiveLines(), out: [LiveLines.Line] = []
        for e in events {
            if !e.heard.isEmpty { l.hear(e.heard, at: e.at) }
            if !e.said.isEmpty, let line = l.say(e.said, at: e.at + 0.2) { out.append(line) }
        }
        if let rest = l.flush() { out.append(rest) }
        return out
    }

    @Test func eachSentenceKeepsItsOwnTranslation() {
        let out = lines([
            (1, "Kubernetes-də bir", "In Kubernetes,"), (2, " neçə pod restart", " several"),
            (3, " olur. Səbəbi", " pods are restarting."), (4, " tap və", " Find"), (5, " mənə yaz.", " the reason and"),
            (6, "", " let me know."),
        ])
        #expect(out == [
            .init(heard: "Kubernetes-də bir neçə pod restart olur.", said: "In Kubernetes, several pods are restarting."),
            .init(heard: "Səbəbi tap və mənə yaz.", said: "Find the reason and let me know."),
        ])
    }

    @Test func shortGreetingsStayWithTheNextSentence() {
        let out = lines([(1, "Здравствуйте.", "Hello."), (3, " Вчера мы закончили проверку.", " Yesterday we finished the review.")])
        #expect(out.map(\.said) == ["Hello. Yesterday we finished the review."])
        #expect(out.map(\.heard) == ["Здравствуйте. Вчера мы закончили проверку."])
    }

    @Test func aShortSentenceRightAfterIsNotSwallowed() {
        let out = lines([
            (1, "Uşaqlar həyətdə oynayırdı, birdən yağış", "The children were playing in the yard,"),
            (2, " başladı və hamı evə qaçdı.", " then suddenly it started raining"),
            (3, " Bu fikir xoşuma gəlir.", " and everyone ran home."), (4, " Amma əvvəlcə", " I like this idea."),
        ])
        #expect(out.map(\.heard) == ["Uşaqlar həyətdə oynayırdı, birdən yağış başladı və hamı evə qaçdı.", "Bu fikir xoşuma gəlir.", "Amma əvvəlcə"])
        #expect(out[1].said == "I like this idea.")
    }

    @Test func speechWithoutFullStopsIsStillPaired() {
        let out = lines([
            (1, "مرحبا بالجميع، انهينا امس", "Welcome everyone,"), (2, " مراجعه العقد مع المورد،", " we finished reviewing the contract"),
            (3, " بقي ان", " with the supplier yesterday."), (4, " نتفق على مواعيد الدفع", " We still have to agree"),
            (7, "", " on the payment dates."),
        ])
        #expect(out.first?.heard == "مرحبا بالجميع، انهينا امس مراجعه العقد مع المورد،")
        #expect(out.last?.heard == "بقي ان نتفق على مواعيد الدفع")
        #expect(out.count == 2)
    }

    @Test func aVeryLongSentenceIsCutAtAComma() {
        let long = (1...14).map { "word\($0)" }.joined(separator: " ") + ", " + (15...27).map { "word\($0)" }.joined(separator: " ")
        #expect(LiveLines.lineEnd(long).map { String(long.prefix($0)) }?.hasSuffix("word14,") == true)
        #expect(LiveLines.lineEnd("Only a few words, then more") == nil)
        #expect(LiveLines.lineEnd("我们昨天完成了合同审查。") != nil)
    }
}

@Suite struct SentenceEndTests {
    @Test(arguments: [
        ("Merhaba. Nasılsın? İyi", 2), ("हम तैयार हैं। चलिए", 1), ("هل أنتم جاهزون؟ نعم", 1), ("Բարև։ Ինչպես եք", 1),
        ("ሰላም። እንዴት", 1), ("It costs 3.5 million", 0), ("am 6. Dezember", 0), ("J. Smith called", 0), ("你好。再见", 1),
    ])
    func everyScriptHasItsFullStop(text: String, ends: Int) {
        #expect(HeardText.sentenceEnds(text).count == ends)
    }

    @Test func thaiIsMeasuredInWords() {
        #expect(HeardText.size("เราตรวจสอบสัญญาเสร็จแล้วเมื่อวานนี้") > 4)
        #expect(HeardText.size("one two three") == 3)
    }
}

@Suite struct SubtitleLanguageTests {
    private let transcriber = ["de-DE", "en-US", "es-ES", "hi-IN", "bn-IN", "pt-BR", "pt-PT", "zh-CN", "zh-TW"]
    private let dictation = ["ar-SA", "de-DE", "hi-IN", "ru-RU", "tr-TR", "nb-NO"]

    private func ears(_ locale: String) -> Recognition.MacEars? { Recognition.ears(locale, transcriber: transcriber, dictation: dictation) }

    @Test func theBetterEngineHearsEachLanguage() {
        #expect(ears("de-DE") == .init(locale: "de-DE", dictation: false))
        #expect(ears("ru-RU") == .init(locale: "ru-RU", dictation: true))
        #expect(ears("hi-IN") == .init(locale: "hi-IN", dictation: true))
        #expect(ears("pt-PT") == .init(locale: "pt-PT", dictation: false))
        #expect(ears("zh-TW") == .init(locale: "zh-TW", dictation: false))
        #expect(ears("bn-BD") == nil)
        #expect(ears("az-AZ") == nil)
    }

    @Test func everyLanguageTheyCanHearCanBeRead() {
        for target in targetLanguages { #expect(hearLanguages.contains { $0.code == target.code }) }
        #expect(Set(hearLanguages.map(\.locale)).count == hearLanguages.count)
    }

    @Test func googleCodesBecomeOurs() {
        #expect(LiveInterpreter.appCode("zh-Hant") == "zh-TW")
        #expect(LiveInterpreter.appCode("pt-BR") == "pt")
        #expect(LiveInterpreter.appCode("no") == "nb")
        #expect(LiveInterpreter.appCode("zh-CN") == "zh-CN")
        #expect(LiveInterpreter.appCode("zh-TW") == "zh-TW")
        #expect(LiveInterpreter.appCode("cmn-Hans-CN") == "zh-CN")
        for lang in speakLanguages { #expect(LiveInterpreter.appCode(LiveInterpreter.googleCode(lang.code)) == lang.code) }
    }

    @Test func theServiceTellsTheLanguageAndItsGoodbye() {
        let json = #"{"serverContent":{"inputTranscription":{"text":"Salam","languageCode":"az"}}}"#
        #expect(LiveInterpreter.parse(Data(json.utf8)).events == [.language("az"), .heard("Salam")])
        #expect(LiveInterpreter.parse(Data(#"{"goAway":{"timeLeft":"50s"}}"#.utf8)).events == [.leaving])
        #expect(LiveInterpreter.parse(Data(#"{"serverContent":{"inputTranscription":{"languageCode":"az"}}}"#.utf8)).events.isEmpty)
    }
}

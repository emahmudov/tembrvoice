import Foundation
import Testing
@testable import Tembr

@Suite struct LiveInterpreterTests {
    private let azerbaijani = speakLanguages.first { $0.code == "az" }!

    @Test func chosenVoiceGoesToGoogle() {
        func voiceName(_ setup: [String: Any]) -> String? {
            let generation = (setup["setup"] as? [String: Any])?["generationConfig"] as? [String: Any]
            let speech = generation?["speechConfig"] as? [String: Any]
            let config = (speech?["voiceConfig"] as? [String: Any])?["prebuiltVoiceConfig"] as? [String: Any]
            return config?["voiceName"] as? String
        }
        #expect(voiceName(LiveInterpreter.setup(from: azerbaijani, target: "en", terms: [], voice: SpeakVoice.female.google)) == "Kore")
        #expect(voiceName(LiveInterpreter.setup(from: azerbaijani, target: "en", terms: [], voice: SpeakVoice.male.google)) == "Charon")
        #expect(voiceName(LiveInterpreter.setup(from: azerbaijani, target: "en", terms: [], voice: SpeakVoice.like.google)) == nil)
    }

    @Test func azerbaijaniKeepsItsHintAfterAnUntranslatedPress() {
        let heard = "Salam, məni yaxşı eşidirsiniz?"
        #expect(!SpeakEngine.dropsHint(from: "az", heard: heard, said: "", voiced: false))
        #expect(SpeakEngine.dropsHint(from: "es", heard: heard, said: "", voiced: false))
        #expect(!SpeakEngine.dropsHint(from: "es", heard: heard, said: "Hello", voiced: true))
        #expect(!SpeakEngine.dropsHint(from: "es", heard: "Hola", said: "", voiced: false))
    }

    @Test func everyLanguagePairGoesThroughGoogle() {
        #expect(needsLiveInterpreter(from: "az", to: "en"))
        #expect(needsLiveInterpreter(from: "en", to: "ru"))
        #expect(needsLiveInterpreter(from: "en", to: "de"))
        #expect(!needsLiveInterpreter(from: "la", to: "xx"))
        #expect(speakLocale(forLanguage: "az") == "az-AZ")
        #expect(targetLanguages.contains { $0.code == "az" })
        #expect(Set(speakLanguages.map(\.locale)).count == speakLanguages.count)
        #expect(!sourceLanguages.contains { $0.code == "az" })
    }

    @Test func aKeySignsInLikeBefore() {
        let request = LiveInterpreter.request(.key("test-key"))
        #expect(request.url?.absoluteString == "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")
        #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "test-key")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func aTokenSignsInAtTheConstrainedAddress() {
        let request = LiveInterpreter.request(.token("auth_tokens/test-token"))
        #expect(request.url?.absoluteString == "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContentConstrained")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Token auth_tokens/test-token")
        #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == nil)
    }

    @Test func setupNamesBothLanguagesAndTheWords() throws {
        let message = LiveInterpreter.setup(from: azerbaijani, target: "ru", terms: ["ClickStack", "rollback"])
        let setup = try #require(message["setup"] as? [String: Any])
        let config = try #require(setup["generationConfig"] as? [String: Any])
        let translation = try #require(config["translationConfig"] as? [String: Any])
        #expect(translation["targetLanguageCode"] as? String == "ru")
        let text = String(decoding: try JSONSerialization.data(withJSONObject: message), as: UTF8.self)
        #expect(text.contains("Azərbaycan dilində"))
        #expect(text.contains("ClickStack, rollback"))
        let georgian = speakLanguages.first { $0.code == "ka" }!
        #expect(LiveInterpreter.hint(from: georgian, target: "ru", terms: []).contains("Georgian"))
        #expect(LiveInterpreter.hint(from: georgian, target: "ru", terms: []).contains("into Russian"))
        let plain = try #require(LiveInterpreter.setup(from: georgian, target: "ru", terms: [], plain: true)["setup"] as? [String: Any])
        #expect(plain["systemInstruction"] == nil)
        #expect(setup["systemInstruction"] != nil)
    }

    @Test func theHintNeverForbidsALanguage() {
        for lang in speakLanguages where lang.code != "az" {
            let hint = LiveInterpreter.hint(from: lang, target: lang.code == "en" ? "es" : "en", terms: [])
            #expect(!hint.contains("never") && !hint.contains("nothing else"))
        }
    }

    @Test func messagesBecomeEvents() {
        let voice = Data([1, 0, 2, 0])
        let json = """
        {"serverContent":{"inputTranscription":{"text":"Sabah görüşək."},"outputTranscription":{"text":"Let's meet tomorrow."},
        "modelTurn":{"parts":[{"inlineData":{"mimeType":"audio/pcm;rate=24000","data":"\(voice.base64EncodedString())"}}]}}}
        """
        let (ready, events) = LiveInterpreter.parse(Data(json.utf8))
        #expect(!ready)
        #expect(events == [.heard("Sabah görüşək."), .said("Let's meet tomorrow."), .voice(voice)])
        #expect(LiveInterpreter.parse(Data(#"{"setupComplete":{}}"#.utf8)).ready)
        #expect(LiveInterpreter.parse(Data("no json".utf8)).events.isEmpty)
    }

    @Test func silenceIsNotVoice() {
        #expect(!LiveInterpreter.loud(Data(count: 12_000)))
        var tone = Data()
        for i in 0..<2_400 { withUnsafeBytes(of: Int16(3_000 * sin(Double(i) / 10)).littleEndian) { tone.append(contentsOf: $0) } }
        #expect(LiveInterpreter.loud(tone))
    }

    @Test func aTurnEndsWhenTheVoiceHasBeenQuiet() {
        let start = Date()
        var turn = LiveTurn(from: "az", to: "en", started: start)
        #expect(!turn.done(at: start + 60))
        turn.released = start + 5
        #expect(!turn.done(at: start + 9))
        #expect(turn.done(at: start + 10))
        turn.firstVoice = start + 3
        turn.pressVoice = start + 3
        turn.lastVoice = start + 8.5
        #expect(!turn.done(at: start + 10))
        #expect(turn.done(at: start + 10.5))
        turn.lastVoice = start + 34.9
        #expect(turn.done(at: start + 35))
    }

    @Test func aSecondPressInTheSameTurnWaitsForItsOwnTranslation() {
        let start = Date()
        var turn = LiveTurn(from: "az", to: "en", started: start)
        turn.firstVoice = start + 2
        turn.pressVoice = start + 2
        turn.lastVoice = start + 4
        turn.released = start + 3
        turn.pressVoice = nil
        turn.released = start + 5
        #expect(turn.awaiting)
        #expect(!turn.done(at: start + 7.5))
        #expect(!turn.done(at: start + 9.9))
        #expect(turn.done(at: start + 10))
        turn.pressVoice = start + 8
        turn.lastVoice = start + 8
        #expect(!turn.done(at: start + 9.9))
        #expect(turn.done(at: start + 10))
    }

    @Test func wordsHeardAfterTheLastTranslatedVoiceKeepTheTurnWaiting() {
        let start = Date()
        var turn = LiveTurn(from: "az", to: "en", started: start)
        turn.pressVoice = start + 1
        turn.lastVoice = start + 2
        turn.heardAt = start + 1.5
        #expect(!turn.untranslated)
        turn.heardAt = start + 3
        #expect(turn.untranslated)
        #expect(!turn.awaiting)
        turn.released = start + 4
        #expect(turn.awaiting)
        #expect(!turn.done(at: start + 5.9))
        #expect(turn.done(at: start + 6))
        turn.lastVoice = start + 5
        #expect(!turn.awaiting)
        #expect(LiveTurn.words("Bir sual da var."))
        #expect(LiveTurn.words("3"))
        #expect(!LiveTurn.words(" ."))
        #expect(!LiveTurn.words(""))
    }
}

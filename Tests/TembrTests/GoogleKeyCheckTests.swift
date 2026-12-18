import Foundation
import Testing
@testable import Tembr

@Suite struct GoogleKeyCheckTests {
    @Test func googleAnswersBecomeVerdicts() {
        #expect(GoogleKey.verdict(status: 200, body: Data()) == .works)
        #expect(GoogleKey.verdict(status: 429, body: Data()) == .works)
        let invalid = Data(#"{"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT"}}"#.utf8)
        #expect(GoogleKey.verdict(status: 400, body: invalid) == .rejected)
        let region = Data(#"{"error":{"code":400,"message":"User location is not supported for the API use.","status":"FAILED_PRECONDITION"}}"#.utf8)
        #expect(GoogleKey.verdict(status: 400, body: region) == .region)
        #expect(GoogleKey.verdict(status: 403, body: Data()) == .rejected)
        #expect(GoogleKey.verdict(status: 503, body: Data()) == .offline)
    }

    @Test func theCheckSendsTheKeyInAHeaderNotTheAddress() {
        #expect(GoogleKey.checkURL.query?.contains("key=") == false)
        #expect(GoogleKey.checkURL.host == "generativelanguage.googleapis.com")
    }

    @Test func everyGoogleLanguageCanBeSpokenAndHeard() {
        for code in ["az", "tr", "hi", "ru", "en", "ar", "pt-PT", "sw", "uz"] {
            #expect(speakLanguages.contains { $0.code == code } || code == "en")
            #expect(targetLanguages.contains { $0.code == code })
        }
        #expect(Set(speakLanguages.map(\.locale)).count == speakLanguages.count)
        #expect(needsLiveInterpreter(from: "en", to: "hi"))
        #expect(needsLiveInterpreter(from: "tr", to: "en"))
    }

    @Test func googleGetsItsOwnCodesForChineseAndPortuguese() throws {
        let english = speakLanguages.first { $0.code == "en" }!
        func code(_ target: String) throws -> String? {
            let setup = try #require(LiveInterpreter.setup(from: english, target: target, terms: [])["setup"] as? [String: Any])
            let config = try #require(setup["generationConfig"] as? [String: Any])
            return (config["translationConfig"] as? [String: Any])?["targetLanguageCode"] as? String
        }
        #expect(try code("zh-CN") == "zh-Hans")
        #expect(try code("zh-TW") == "zh-Hant")
        #expect(try code("pt") == "pt-BR")
        #expect(try code("pt-PT") == "pt-PT")
        #expect(try code("de") == "de")
    }

    @Test func theyNeverHearTheLanguageYouSpeak() {
        let turkish = speakLanguages.first { $0.code == "tr" }!
        #expect(!Languages.hear(except: turkish).contains { $0.code == "tr" })
        #expect(Languages.defaultTarget(speaking: "en") != "en")
        #expect(Languages.defaultTarget(speaking: "tr") != "tr")
    }

    @Test func menuTitlesShowTheNativeAndEnglishNames() {
        let turkish = speakLanguages.first { $0.code == "tr" }!
        #expect(turkish.menuTitle == "Türkçe — Turkish")
        let english = speakLanguages.first { $0.code == "en" }!
        #expect(english.menuTitle == "English")
    }
}

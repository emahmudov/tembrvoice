import Testing
@testable import Tembr

struct LanguageNameTests {
    @Test func languagesShowEnglishNames() {
        #expect(speakLanguages.first { $0.code == "az" }?.name == "Azerbaijani")
        #expect(speakLanguages.first { $0.code == "es" }?.name == "Spanish")
        #expect(speakLanguages.first { $0.code == "az" }?.native == "Azərbaycanca")
    }

    @Test func differentLanguagesHaveDifferentNames() {
        var codes: [String: Set<String>] = [:]
        for lang in hearLanguages { codes[lang.name, default: []].insert(lang.code) }
        #expect(codes.values.allSatisfy { $0.count == 1 })
        #expect(hearLanguages.allSatisfy { $0.name != $0.code })
    }
}

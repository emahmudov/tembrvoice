import AVFoundation
import Foundation

// MARK: - Live interpreting by Google

let liveLanguages: [Lang] = [
    .init(name: "Azərbaycanca", locale: "az-AZ", code: "az"),
    .init(name: "Русский", locale: "ru-RU", code: "ru"),
    .init(name: "Türkçe", locale: "tr-TR", code: "tr"),
    .init(name: "ქართული", locale: "ka-GE", code: "ka"),
    .init(name: "Қазақша", locale: "kk-KZ", code: "kk"),
    .init(name: "Oʻzbekcha", locale: "uz-UZ", code: "uz"),
    .init(name: "Українська", locale: "uk-UA", code: "uk"),
    .init(name: "Afrikaans", locale: "af-ZA", code: "af"),
    .init(name: "Akan", locale: "ak-GH", code: "ak"),
    .init(name: "Shqip", locale: "sq-AL", code: "sq"),
    .init(name: "አማርኛ", locale: "am-ET", code: "am"),
    .init(name: "العربية", locale: "ar-SA", code: "ar"),
    .init(name: "Հայերեն", locale: "hy-AM", code: "hy"),
    .init(name: "Euskara", locale: "eu-ES", code: "eu"),
    .init(name: "Беларуская", locale: "be-BY", code: "be"),
    .init(name: "বাংলা", locale: "bn-BD", code: "bn"),
    .init(name: "Български", locale: "bg-BG", code: "bg"),
    .init(name: "မြန်မာ", locale: "my-MM", code: "my"),
    .init(name: "Català", locale: "ca-ES", code: "ca"),
    .init(name: "Hrvatski", locale: "hr-HR", code: "hr"),
    .init(name: "Čeština", locale: "cs-CZ", code: "cs"),
    .init(name: "Dansk", locale: "da-DK", code: "da"),
    .init(name: "Nederlands", locale: "nl-NL", code: "nl"),
    .init(name: "Eesti", locale: "et-EE", code: "et"),
    .init(name: "Filipino", locale: "fil-PH", code: "fil"),
    .init(name: "Suomi", locale: "fi-FI", code: "fi"),
    .init(name: "Galego", locale: "gl-ES", code: "gl"),
    .init(name: "Ελληνικά", locale: "el-GR", code: "el"),
    .init(name: "ગુજરાતી", locale: "gu-IN", code: "gu"),
    .init(name: "Hausa", locale: "ha-NG", code: "ha"),
    .init(name: "עברית", locale: "he-IL", code: "he"),
    .init(name: "हिन्दी", locale: "hi-IN", code: "hi"),
    .init(name: "Magyar", locale: "hu-HU", code: "hu"),
    .init(name: "Íslenska", locale: "is-IS", code: "is"),
    .init(name: "Bahasa Indonesia", locale: "id-ID", code: "id"),
    .init(name: "Italiano", locale: "it-IT", code: "it"),
    .init(name: "Basa Jawa", locale: "jv-ID", code: "jv"),
    .init(name: "ಕನ್ನಡ", locale: "kn-IN", code: "kn"),
    .init(name: "ខ្មែរ", locale: "km-KH", code: "km"),
    .init(name: "Kinyarwanda", locale: "rw-RW", code: "rw"),
    .init(name: "ລາວ", locale: "lo-LA", code: "lo"),
    .init(name: "Latviešu", locale: "lv-LV", code: "lv"),
    .init(name: "Lietuvių", locale: "lt-LT", code: "lt"),
    .init(name: "Македонски", locale: "mk-MK", code: "mk"),
    .init(name: "Bahasa Melayu", locale: "ms-MY", code: "ms"),
    .init(name: "മലയാളം", locale: "ml-IN", code: "ml"),
    .init(name: "मराठी", locale: "mr-IN", code: "mr"),
    .init(name: "Монгол", locale: "mn-MN", code: "mn"),
    .init(name: "नेपाली", locale: "ne-NP", code: "ne"),
    .init(name: "Norsk bokmål", locale: "nb-NO", code: "nb"),
    .init(name: "فارسی", locale: "fa-IR", code: "fa"),
    .init(name: "Polski", locale: "pl-PL", code: "pl"),
    .init(name: "Português europeu", locale: "pt-PT", code: "pt-PT"),
    .init(name: "ਪੰਜਾਬੀ", locale: "pa-IN", code: "pa"),
    .init(name: "Română", locale: "ro-RO", code: "ro"),
    .init(name: "Српски", locale: "sr-RS", code: "sr"),
    .init(name: "سنڌي", locale: "sd-PK", code: "sd"),
    .init(name: "සිංහල", locale: "si-LK", code: "si"),
    .init(name: "Slovenčina", locale: "sk-SK", code: "sk"),
    .init(name: "Slovenščina", locale: "sl-SI", code: "sl"),
    .init(name: "Basa Sunda", locale: "su-ID", code: "su"),
    .init(name: "Kiswahili", locale: "sw-KE", code: "sw"),
    .init(name: "Svenska", locale: "sv-SE", code: "sv"),
    .init(name: "தமிழ்", locale: "ta-IN", code: "ta"),
    .init(name: "తెలుగు", locale: "te-IN", code: "te"),
    .init(name: "ไทย", locale: "th-TH", code: "th"),
    .init(name: "اردو", locale: "ur-PK", code: "ur"),
    .init(name: "Tiếng Việt", locale: "vi-VN", code: "vi"),
    .init(name: "isiZulu", locale: "zu-ZA", code: "zu"),
]

let speakLanguages = sourceLanguages + liveLanguages

let googleLanguageCodes: Set<String> = Set(liveLanguages.map(\.code)).union(["en", "ja", "zh-CN", "zh-TW", "ko", "es", "fr", "de", "pt"])

func needsLiveInterpreter(from: String, to: String) -> Bool {
    googleLanguageCodes.contains(from) || googleLanguageCodes.contains(to)
}

enum LiveAuth: Equatable, Sendable {
    case key(String)
    case token(String)
}

final class LiveInterpreter: RecognitionStream, @unchecked Sendable {
    enum Event: Equatable, Sendable {
        case heard(String)
        case said(String)
        case voice(Data)
        case language(String)
        case leaving
        case closed(String)
    }

    static let model = "models/gemini-4-live-translate"
    static let service = "google"
    private static let address = URL(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")!
    private static let tokenAddress = URL(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContentConstrained")!
    private static let chunk = 3_200
    static let chunkSeconds = 0.1

    let target: String
    let voice: String?
    let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false)!
    let results = AsyncThrowingStream<Recognition.Piece, Error> { $0.finish() }

    private let onEvent: @MainActor (LiveInterpreter, Event) -> Void
    private let queue = DispatchQueue(label: Brand.label("live"), qos: .userInitiated)
    private let socket: URLSessionWebSocketTask
    private var ready = false
    private var over = false
    private var waiting = Data()
    private var silence: DispatchSourceTimer?

    init(auth: LiveAuth, from: Lang, target: String, terms: [String], plain: Bool = false, voice: String? = nil,
         onEvent: @escaping @MainActor (LiveInterpreter, Event) -> Void) {
        self.target = target
        self.voice = voice
        self.onEvent = onEvent
        socket = GoogleKey.session.webSocketTask(with: Self.request(auth))
        socket.maximumMessageSize = 4 << 20
        socket.resume()
        post(Self.setup(from: from, target: target, terms: terms, plain: plain, voice: voice))
        receive()
    }

    // MARK: In

    func append(_ buffer: AVAudioPCMBuffer) {
        guard let samples = buffer.int16ChannelData, buffer.frameLength > 0 else { return }
        let bytes = Data(bytes: samples[0], count: Int(buffer.frameLength) * 2)
        queue.async { self.push(bytes) }
    }

    func talk() {
        queue.async {
            self.silence?.cancel()
            self.silence = nil
        }
    }

    func pause() {
        queue.async {
            guard self.silence == nil, !self.over else { return }
            self.push(Data(count: Self.chunk - self.waiting.count % Self.chunk))
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now() + Self.chunkSeconds, repeating: Self.chunkSeconds)
            timer.setEventHandler { self.push(Data(count: Self.chunk)) }
            timer.resume()
            self.silence = timer
        }
    }

    func close() { queue.async { self.end() } }

    func finalize(through seconds: Double) async throws {}
    func finish() async {}
    func cancel() async {}

    private func push(_ bytes: Data) {
        guard !over else { return }
        waiting.append(bytes)
        guard ready else { return }
        while waiting.count >= Self.chunk {
            post(Self.audio(waiting.prefix(Self.chunk)))
            waiting = Data(waiting.dropFirst(Self.chunk))
        }
    }

    private func post(_ message: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        socket.send(.string(String(decoding: data, as: UTF8.self))) { [weak self] error in
            guard let error, let self else { return }
            self.queue.async { self.fail(error) }
        }
    }

    // MARK: Out

    private func receive() {
        socket.receive { [weak self] result in
            guard let self else { return }
            self.queue.async {
                switch result {
                case .success(.string(let s)): self.take(Data(s.utf8)); self.receive()
                case .success(.data(let d)): self.take(d); self.receive()
                case .success: self.receive()
                case .failure(let error): self.fail(error)
                }
            }
        }
    }

    private func take(_ data: Data) {
        guard !over else { return }
        let (isReady, events) = Self.parse(data)
        if isReady {
            ready = true
            push(Data())
        }
        events.forEach(deliver)
    }

    private func fail(_ error: Error) {
        guard !over else { return }
        let reason = socket.closeReason.map { String(decoding: $0, as: UTF8.self) } ?? ""
        end()
        deliver(.closed(reason.isEmpty ? error.localizedDescription : reason))
    }

    private func end() {
        over = true
        silence?.cancel()
        silence = nil
        waiting = Data()
        socket.cancel(with: .normalClosure, reason: nil)
    }

    private func deliver(_ event: Event) {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.onEvent(self, event) } }
    }

    // MARK: Messages (pure)

    static func request(_ auth: LiveAuth) -> URLRequest {
        let (url, header, value): (URL, String, String) = switch auth {
        case .key(let key): (address, "x-goog-api-key", key)
        case .token(let token): (tokenAddress, "Authorization", "Token \(token)")
        }
        var request = URLRequest(url: url)
        request.setValue(value, forHTTPHeaderField: header)
        return request
    }

    static func hint(from: Lang, target: String, terms: [String]) -> String {
        let words = terms.joined(separator: ", ")
        if from.code == "az" {
            return "Danışan şəxs Azərbaycan dilində danışır və cümlələrin içində ingiliscə sözlər işlədir. "
                + "Nitqi yalnız Azərbaycan dili kimi eşit; türk, rus, fars və ya başqa dil deyil. "
                + (words.isEmpty ? "" : "Rast gələ biləcək sözlər: \(words). ")
                + "Hər cümləni sona qədər tərcümə et, əlavə heç nə demə."
        }
        let name = TranslationService.englishName(from.code)
        return "The speaker talks \(name)" + (from.code == "en" ? ". " : ", sometimes with English words. ")
            + (words.isEmpty ? "" : "Words that may come up: \(words). ")
            + "Translate every sentence completely into \(TranslationService.englishName(target))."
    }

    static func googleCode(_ code: String) -> String {
        switch code {
        case "zh-CN": "zh-Hans"
        case "zh-TW": "zh-Hant"
        case "pt": "pt-BR"
        default: code
        }
    }

    static func appCode(_ code: String) -> String {
        if code.hasPrefix("zh") || code.hasPrefix("cmn") || code.hasPrefix("yue") {
            return ["Hant", "TW", "HK", "MO"].contains(where: code.contains) || code.hasPrefix("yue") ? "zh-TW" : "zh-CN"
        }
        switch code {
        case "zh", "zh-Hans", "cmn", "cmn-Hans-CN": return "zh-CN"
        case "zh-Hant", "cmn-Hant-TW": return "zh-TW"
        case "no": return "nb"
        case "pt-PT": return code
        default: return String(code.prefix { $0 != "-" })
        }
    }

    static func setup(from: Lang, target: String, terms: [String], plain: Bool = false, voice: String? = nil) -> [String: Any] {
        var generation: [String: Any] = [
            "responseModalities": ["AUDIO"],
            "translationConfig": ["targetLanguageCode": googleCode(target), "echoTargetLanguage": true] as [String: Any],
        ]
        if let voice { generation["speechConfig"] = ["voiceConfig": ["prebuiltVoiceConfig": ["voiceName": voice]]] }
        var setup: [String: Any] = [
            "model": model,
            "inputAudioTranscription": [String: String](),
            "outputAudioTranscription": [String: String](),
            "generationConfig": generation,
        ]
        if !plain { setup["systemInstruction"] = ["parts": [["text": hint(from: from, target: target, terms: terms)]]] }
        return ["setup": setup]
    }

    static func audio(_ pcm: Data) -> [String: Any] {
        ["realtimeInput": ["audio": ["data": pcm.base64EncodedString(), "mimeType": "audio/pcm;rate=16000"]]]
    }

    static func parse(_ data: Data) -> (ready: Bool, events: [Event]) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return (false, []) }
        var out: [Event] = []
        let content = root["serverContent"] as? [String: Any]
        func text(_ key: String) -> String? { (content?[key] as? [String: Any])?["text"] as? String }
        if let t = text("inputTranscription"), !t.isEmpty {
            if let code = (content?["inputTranscription"] as? [String: Any])?["languageCode"] as? String { out.append(.language(code)) }
            out.append(.heard(t))
        }
        if let t = text("outputTranscription"), !t.isEmpty { out.append(.said(t)) }
        for part in (content?["modelTurn"] as? [String: Any])?["parts"] as? [[String: Any]] ?? [] {
            guard let b64 = (part["inlineData"] as? [String: Any])?["data"] as? String,
                  let pcm = Data(base64Encoded: b64), !pcm.isEmpty else { continue }
            out.append(.voice(pcm))
        }
        if root["goAway"] != nil { out.append(.leaving) }
        return (root["setupComplete"] != nil, out)
    }

    static func loud(_ pcm: Data, threshold: Float = 0.004) -> Bool {
        let window = 480
        return pcm.withUnsafeBytes { raw in
            let s = raw.bindMemory(to: Int16.self)
            var i = 0
            while i + window <= s.count {
                var sum: Float = 0
                for k in i..<(i + window) { let v = Float(Int16(littleEndian: s[k])) / 32768; sum += v * v }
                if (sum / Float(window)).squareRoot() > threshold { return true }
                i += window
            }
            return false
        }
    }
}

// MARK: - One thing said, from the press to the end of the translated voice

struct LiveTurn {
    static let quiet = 2.0
    static let patience = 5.0
    static let limit = 30.0

    let from: String
    let to: String
    var started = Date()
    var heard = ""
    var said = ""
    var released: Date?
    var firstVoice: Date?
    var lastVoice: Date?
    var pressVoice: Date?
    var heardAt: Date?

    var untranslated: Bool { (heardAt ?? .distantPast) > (lastVoice ?? .distantPast) }

    var awaiting: Bool { released != nil && (pressVoice == nil || untranslated) }

    static func words(_ text: String) -> Bool { text.contains { $0.isLetter || $0.isNumber } }

    func done(at now: Date) -> Bool {
        guard let released else { return false }
        let silent = now.timeIntervalSince(max(released, lastVoice ?? released))
        return silent >= (pressVoice == nil ? Self.patience : Self.quiet) || now.timeIntervalSince(released) >= Self.limit
    }
}

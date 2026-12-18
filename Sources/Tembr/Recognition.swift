import AVFoundation
import CoreMedia
import Speech

enum Recognition {
    nonisolated(unsafe) static var forceLegacy = DevBuild.isDev && Brand.env("RECOGNIZER") == "legacy"
    nonisolated(unsafe) static var forceCloud = DevBuild.isDev && Brand.env("RECOGNIZER") == "cloud"

    static var cloudOnly: Bool {
        #if arch(x86_64)
        return true
        #else
        return forceCloud
        #endif
    }

    nonisolated(unsafe) static var serverPreferred = false

    nonisolated(unsafe) static var cloudHear: (@MainActor @Sendable (_ wav: Data, _ seconds: Double, _ locale: String?) async -> CloudHeard?)?

    nonisolated(unsafe) static var host: ((_ locale: String, _ drafts: Bool) throws -> RecognitionStream)?

    static var legacy: Bool {
        if host != nil || cloudOnly { return false }
        if #available(macOS 26, *) { return forceLegacy }
        return true
    }

    static var name: String { cloudOnly ? "cloud" : host != nil ? "mac-host" : legacy ? "legacy" : "analyzer" }

    // MARK: Which engine on this Mac hears a language

    struct MacEars: Equatable, Sendable {
        let locale: String
        let dictation: Bool
    }

    nonisolated(unsafe) static var transcriberLocales: [String] = []
    nonisolated(unsafe) static var dictationLocales: [String] = []
    private static let betterInDictation: Set<String> = ["hi"]
    private static let onlyRomanized: Set<String> = ["bn", "gu", "kn", "ml", "mr", "ne", "pa", "ta", "te", "ur"]

    static func loadLocales() async {
        guard !legacy, !cloudOnly, #available(macOS 26, *) else { return }
        transcriberLocales = await SpeechTranscriber.supportedLocales.map { $0.identifier(.bcp47) }
        dictationLocales = await DictationTranscriber.supportedLocales.map { $0.identifier(.bcp47) }
    }

    static func ears(_ locale: String) -> MacEars? {
        if transcriberLocales.isEmpty, dictationLocales.isEmpty {
            return sourceLanguages.contains { $0.locale == locale } ? MacEars(locale: locale, dictation: false) : nil
        }
        return ears(locale, transcriber: transcriberLocales, dictation: dictationLocales)
    }

    static func ears(_ locale: String, transcriber: [String], dictation: [String]) -> MacEars? {
        let language = base(locale)
        guard !onlyRomanized.contains(language) else { return nil }
        func match(_ list: [String]) -> String? { list.contains(locale) ? locale : list.first { base($0) == language } }
        let spoken = match(transcriber).map { MacEars(locale: $0, dictation: false) }
        let dictated = match(dictation).map { MacEars(locale: $0, dictation: true) }
        return betterInDictation.contains(language) ? dictated ?? spoken : spoken ?? dictated
    }

    static func macHears(_ locale: String) -> Bool { !cloudOnly && !legacy && ears(locale) != nil }

    private static func base(_ locale: String) -> String { String(locale.prefix { $0 != "-" }) }

    static var hasOnDeviceTranslation: Bool {
        if #available(macOS 26, *) { return true }
        return false
    }

    struct Piece: Sendable {
        var text: String
        var isFinal: Bool
        var start: Double
        var end: Double
        var confidence: Double?
        var language: String? = nil
        var translation: String? = nil
    }

    struct Run: Sendable, Equatable {
        var text: String
        var start: Double
        var end: Double
    }

    nonisolated(unsafe) static var recordTrackOff = DevBuild.isDev && Brand.env("RECORD_TRACK") == "off"

    static var recordTrack: Bool { host == nil && !cloudOnly && !legacy && !recordTrackOff }

    static func startRecord(_ locale: String, format: AVAudioFormat) async throws -> RecordHearing? {
        guard recordTrack, let ears = ears(locale), !ears.dictation, #available(macOS 26, *) else { return nil }
        return try await RecordTrack.start(ears.locale, format: format)
    }

    enum ModelStatus { case installed, downloadable, unsupported }

    static var isAvailable: Bool {
        if host != nil || cloudOnly { return true }
        if !legacy, #available(macOS 26, *) { return SpeechTranscriber.isAvailable || !dictationLocales.isEmpty }
        return true
    }

    static func authorize() async -> Bool {
        guard legacy else { return true }
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return true
        case .denied, .restricted: return false
        default:
            return await withCheckedContinuation { cont in
                SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0 == .authorized) }
            }
        }
    }

    static var authorizationDenied: Bool {
        legacy && [.denied, .restricted].contains(SFSpeechRecognizer.authorizationStatus())
    }

    static var dictationEnabled: Bool {
        guard legacy else { return true }
        let domain = "com.apple.assistant.support" as CFString
        func on(_ key: String) -> Bool {
            (CFPreferencesCopyAppValue(key as CFString, domain) as? NSNumber)?.boolValue ?? false
        }
        return on("Dictation Enabled") || on("Assistant Enabled")
    }

    static var ready: Bool {
        !legacy || (dictationEnabled && SFSpeechRecognizer.authorizationStatus() == .authorized)
    }

    static let errorDomain = Brand.label("speech")

    static let dictationOff = NSError(domain: errorDomain, code: 3,
                                      userInfo: [NSLocalizedDescriptionKey: L("请在系统设置 › 键盘里打开“听写”")])
    static let notAllowed = NSError(domain: errorDomain, code: 2,
                                    userInfo: [NSLocalizedDescriptionKey: L("请在系统设置里允许\(appDisplayName)使用“语音识别”")])

    static func needsUser(_ error: Error) -> Bool {
        let ns = error as NSError
        return ns.domain == errorDomain && [2, 3, 4].contains(ns.code)
    }

    static func installedLocales() async -> Set<String> {
        if cloudOnly { return Set(sourceLanguages.map(\.locale)) }
        if !legacy, #available(macOS 26, *) {
            let spoken = Set(await SpeechTranscriber.installedLocales.map { $0.identifier(.bcp47) })
            let dictated = Set(await DictationTranscriber.installedLocales.map { $0.identifier(.bcp47) })
            return Set(hearLanguages.map(\.locale).filter { locale in
                guard let ears = ears(locale) else { return false }
                return (ears.dictation ? dictated : spoken).contains(ears.locale)
            })
        }
        return Set(hearLanguages.map(\.locale).filter { LegacyStream.onDevice($0) })
    }

    static func status(_ locale: String) async -> ModelStatus {
        if host != nil || cloudOnly { return .installed }
        if !legacy, #available(macOS 26, *) {
            guard ears(locale) != nil else { return .unsupported }
            switch await AssetInventory.status(forModules: [Analyzer.module(locale)]) {
            case .installed: return .installed
            case .unsupported: return .unsupported
            default: return .downloadable
            }
        }
        return LegacyStream.onDevice(locale) ? .installed : .downloadable
    }

    static func install(_ locale: String, progress: @MainActor (Progress) -> Void = { _ in }) async throws {
        if host != nil || cloudOnly { return }
        if !legacy, #available(macOS 26, *) {
            let t = Analyzer.module(locale)
            if await AssetInventory.status(forModules: [t]) == .unsupported { throw unsupported(locale) }
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [t]) {
                await progress(request.progress)
                try await request.downloadAndInstall()
            }
            return
        }
        guard dictationEnabled else { throw dictationOff }
        if !LegacyStream.onDevice(locale) { throw addToDictation(locale) }
    }

    static func reservedLocales() async -> [String] {
        guard !legacy, !cloudOnly, #available(macOS 26, *) else { return [] }
        return await AssetInventory.reservedLocales.map { $0.identifier(.bcp47) }
    }

    static func release(_ locale: String) async -> Bool {
        guard !legacy, !cloudOnly, #available(macOS 26, *) else { return false }
        return await AssetInventory.release(reservedLocale: Locale(identifier: locale.replacingOccurrences(of: "-", with: "_")))
    }

    static func addToDictation(_ locale: String) -> NSError {
        let name = hearLanguages.first { $0.locale == locale }?.name ?? locale
        return NSError(domain: errorDomain, code: 4,
                       userInfo: [NSLocalizedDescriptionKey: L("请在系统设置 › 键盘 › 听写里添加\(name)，下载好后可用")])
    }

    static func unsupported(_ locale: String) -> NSError {
        let name = hearLanguages.first { $0.locale == locale }?.name ?? locale
        return NSError(domain: errorDomain, code: 1, userInfo: [NSLocalizedDescriptionKey: L("本机不支持\(name)识别")])
    }

    static func start(_ locale: String, drafts: Bool, confidence: Bool = false, speaking: Bool = false,
                      background: Bool = false) async throws -> RecognitionStream {
        if let host { return try host(locale, drafts) }
        if cloudOnly { return cloudStream(speaking ? nil : locale) }
        if !legacy, #available(macOS 26, *) {
            return try await Analyzer.start(locale, drafts: drafts, confidence: confidence)
        }
        guard await authorize() else { throw notAllowed }
        guard dictationEnabled else { throw dictationOff }
        return try LegacyStream(locale: locale, drafts: drafts, role: speaking ? .speak : background ? .background : drafts ? .listen : .other)
    }

    static func format(_ locale: String, drafts: Bool) async -> AVAudioFormat {
        if cloudOnly { return cloudStream(nil).format }
        if !legacy, #available(macOS 26, *) {
            return await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [Analyzer.module(locale, drafts: drafts)])
                ?? AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false)!
        }
        return LegacyStream.audioFormat
    }

    static func startNow(_ locale: String, drafts: Bool, format: AVAudioFormat) -> RecognitionStream {
        if cloudOnly { return CloudStream(format: format) { _, _ in nil } }
        return DeferredStream(locale, drafts: drafts, format: format)
    }

    static func cloudStream(_ locale: String?) -> CloudStream {
        CloudStream { wav, seconds in await cloudHear?(wav, seconds, locale) }
    }

    static func transcribe(_ buffers: [AVAudioPCMBuffer], locale: String) async -> (text: String, confidence: Double, letters: Int)? {
        guard !cloudOnly, await status(locale) == .installed else { return nil }
        let gated = legacy
        if gated {
            guard await LegacyStream.Gate.enterClip() else { return nil }
        }
        defer { if gated { LegacyStream.Gate.leaveClip() } }
        guard let stream = try? await start(locale, drafts: false, confidence: true) else { return nil }
        let collector = Task { () -> [Piece] in
            var out: [Piece] = []
            do { for try await p in stream.results where p.isFinal { out.append(p) } } catch {}
            return out
        }
        let conv = PCMConverter()
        for b in buffers { if let c = conv.convert(b, to: stream.format) { stream.append(c) } }
        await stream.finish()
        let pieces = await collector.value
        var weighted = 0.0, letters = 0
        for p in pieces {
            let n = p.text.filter { !$0.isWhitespace && !$0.isPunctuation }.count
            letters += n
            weighted += (p.confidence ?? 0) * Double(n)
        }
        let text = pieces.map { $0.text.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        return (text, letters > 0 ? weighted / Double(letters) : 0, letters)
    }
}

protocol RecognitionStream: AnyObject, Sendable {
    var format: AVAudioFormat { get }
    var results: AsyncThrowingStream<Recognition.Piece, Error> { get }
    func append(_ buffer: AVAudioPCMBuffer)
    func finalize(through seconds: Double) async throws
    func finish() async
    func cancel() async
}

// MARK: - macOS 26: SpeechAnalyzer

@available(macOS 26, *)
final class Analyzer: RecognitionStream, @unchecked Sendable {
    let format: AVAudioFormat
    let results: AsyncThrowingStream<Recognition.Piece, Error>
    private let analyzer: SpeechAnalyzer
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let reader: Task<Void, Never>

    static func transcriber(_ locale: String, drafts: Bool = false, confidence: Bool = false) -> SpeechTranscriber {
        SpeechTranscriber(locale: Locale(identifier: locale), transcriptionOptions: [],
                          reportingOptions: drafts ? [.volatileResults, .fastResults] : [],
                          attributeOptions: confidence ? [.transcriptionConfidence] : [])
    }

    static func module(_ locale: String, drafts: Bool = false, confidence: Bool = false) -> any SpeechModule {
        let ears = Recognition.ears(locale) ?? .init(locale: locale, dictation: false)
        guard ears.dictation else { return transcriber(ears.locale, drafts: drafts, confidence: confidence) }
        return DictationTranscriber(locale: Locale(identifier: ears.locale), contentHints: [.farField], transcriptionOptions: [.punctuation],
                                    reportingOptions: drafts ? [.volatileResults, .frequentFinalization] : [],
                                    attributeOptions: confidence ? [.audioTimeRange, .transcriptionConfidence] : [.audioTimeRange])
    }

    static func start(_ locale: String, drafts: Bool, confidence: Bool) async throws -> Analyzer {
        let t = module(locale, drafts: drafts, confidence: confidence)
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t])
            ?? AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false)!
        let analyzer = SpeechAnalyzer(modules: [t])
        try await analyzer.prepareToAnalyze(in: format)
        let (stream, input) = AsyncStream.makeStream(of: AnalyzerInput.self, bufferingPolicy: .unbounded)
        let me = Analyzer(t, analyzer: analyzer, format: format, input: input)
        try await analyzer.start(inputSequence: stream)
        return me
    }

    private init(_ t: any SpeechModule, analyzer: SpeechAnalyzer, format: AVAudioFormat,
                 input: AsyncStream<AnalyzerInput>.Continuation) {
        self.analyzer = analyzer
        self.format = format
        self.input = input
        let (results, out) = AsyncThrowingStream.makeStream(of: Recognition.Piece.self)
        self.results = results
        func piece(_ text: AttributedString, _ isFinal: Bool, _ range: CMTimeRange) -> Recognition.Piece {
            var weighted = 0.0, chars = 0
            for run in text.runs {
                guard let c = run.transcriptionConfidence else { continue }
                let len = text[run.range].characters.count
                weighted += c * Double(len)
                chars += len
            }
            return .init(text: String(text.characters), isFinal: isFinal,
                         start: CMTimeGetSeconds(range.start), end: CMTimeGetSeconds(range.end),
                         confidence: chars > 0 ? weighted / Double(chars) : nil)
        }
        reader = Task {
            do {
                if let t = t as? SpeechTranscriber {
                    for try await r in t.results { out.yield(piece(r.text, r.isFinal, r.range)) }
                } else if let d = t as? DictationTranscriber {
                    for try await r in d.results { out.yield(piece(r.text, r.isFinal, r.range)) }
                }
                out.finish()
            } catch {
                out.finish(throwing: error)
            }
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) { input.yield(AnalyzerInput(buffer: buffer)) }

    func finalize(through seconds: Double) async throws {
        try await analyzer.finalize(through: CMTime(seconds: seconds, preferredTimescale: 1000))
    }

    func finish() async {
        input.finish()
        do { try await analyzer.finalizeAndFinishThroughEndOfInput() } catch { debugLog("analyzer finish: \(error)") }
        await reader.value
    }

    func cancel() async {
        input.finish()
        await analyzer.cancelAndFinishNow()
    }
}

// MARK: - macOS 14.4–15: SFSpeechRecognizer

final class LegacyStream: RecognitionStream, @unchecked Sendable {
    static let audioFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    let format = LegacyStream.audioFormat
    let results: AsyncThrowingStream<Recognition.Piece, Error>
    private let out: AsyncThrowingStream<Recognition.Piece, Error>.Continuation
    private let recognizer: SFSpeechRecognizer
    private let drafts: Bool
    private let queue = OperationQueue()
    private let lock = NSLock()

    private static let quiet: Float = 0.01
    private static let pause = 0.7
    private static let longest = 45.0
    private static let preroll = 0.3
    private static let holdLimit = 12.0

    private struct Line {
        let request: SFSpeechAudioBufferRecognitionRequest
        var task: SFSpeechRecognitionTask?
        let start: Double
        var draft = ""
        var endAt: Double?
    }
    enum Gate {
        private static let lock = NSLock()
        nonisolated(unsafe) private static var liveLines = 0
        nonisolated(unsafe) private static var clips = 0

        static func enterClip() async -> Bool {
            for _ in 0..<150 {
                let ok = lock.withLock { () -> Bool in
                    guard liveLines == 0, clips == 0 else { return false }
                    clips += 1
                    return true
                }
                if ok { return true }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            debugLog("legacy recognizer: no pause for a language check")
            return false
        }
        static func leaveClip() { lock.withLock { clips -= 1 } }
        static var clipRunning: Bool { lock.withLock { clips > 0 } }
        nonisolated(unsafe) private static var speakers = 0
        static var speaking: Bool { lock.withLock { speakers > 0 } }
        static func speaker(_ delta: Int) { lock.withLock { speakers += delta } }

        nonisolated(unsafe) private static var backgroundLines = 0
        nonisolated(unsafe) private static var meetingWaiting = false
        static func backgroundLine(_ delta: Int) { lock.withLock { backgroundLines += delta } }
        static var backgroundBusy: Bool { lock.withLock { backgroundLines > 0 } }
        static func meetingWaits(_ on: Bool) { lock.withLock { meetingWaiting = on } }
        static var meetingBusy: Bool { lock.withLock { liveLines > 0 || speakers > 0 || clips > 0 || meetingWaiting } }
        static func liveLine(_ delta: Int) { lock.withLock { liveLines += delta } }
    }

    private var lines: [Int: Line] = [:]
    private var current: Int?
    private var nextID = 0
    private var fed = 0.0
    private var silence = 0.0
    private var heardVoice = false
    private var recent: [AVAudioPCMBuffer] = []
    private var recentSeconds = 0.0
    private enum Held {
        case nothing
        case quiet
        case speech
    }
    private var held = Held.nothing
    private func hold(_ buffer: AVAudioPCMBuffer, seconds: Double, voiced: Bool) {
        recent.append(buffer)
        recentSeconds += seconds
        fed += seconds
        if voiced || held == .speech { held = .speech } else { held = .quiet }
    }
    private var finished = false
    private var finishWaiter: CheckedContinuation<Void, Never>?
    private var heldDraft: (id: Int, piece: Recognition.Piece)?

    static func onDevice(_ locale: String) -> Bool {
        guard let r = SFSpeechRecognizer(locale: Locale(identifier: locale)) else { return false }
        return r.supportsOnDeviceRecognition
    }

    enum Role { case listen, speak, background, other }
    private let role: Role
    private var spoke = false

    init(locale: String, drafts: Bool, role: Role = .other) throws {
        guard let r = SFSpeechRecognizer(locale: Locale(identifier: locale)), r.supportsOnDeviceRecognition else {
            throw Recognition.unsupported(locale)
        }
        recognizer = r
        self.drafts = drafts
        self.role = role
        queue.maxConcurrentOperationCount = 1
        recognizer.queue = queue
        (results, out) = AsyncThrowingStream.makeStream(of: Recognition.Piece.self)
        if role == .speak { Gate.speaker(1); spoke = true }
        if drafts { debugLog("legacy recognizer \(locale) available=\(r.isAvailable)") }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        let n = Int(buffer.frameLength)
        guard n > 0, let d = buffer.floatChannelData else { return }
        var sum: Float = 0
        for i in 0..<n { sum += d[0][i] * d[0][i] }
        let voiced = (sum / Float(n)).squareRoot() >= Self.quiet
        let seconds = Double(n) / buffer.format.sampleRate
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return }
        if role == .listen, Gate.speaking {
            if current != nil { end() }
            hold(buffer, seconds: seconds, voiced: voiced)
            while recentSeconds > Self.holdLimit, recent.count > 1 {
                recentSeconds -= Double(recent.removeFirst().frameLength) / buffer.format.sampleRate
            }
            return
        }
        if current == nil {
            let importing = role == .listen && Gate.backgroundBusy
            if voiced || held != .nothing, (!lines.isEmpty || Gate.clipRunning || importing), recentSeconds < Self.holdLimit {
                if importing { Gate.meetingWaits(true) }
                hold(buffer, seconds: seconds, voiced: voiced)
                return
            }
            if held == .quiet, !voiced { held = .nothing }
            if voiced || held != .nothing {
                let spokenBefore = held == .speech
                held = .nothing
                begin(at: fed - recentSeconds)
                for b in recent { lines[current!]?.request.append(b) }
                recent = []
                recentSeconds = 0
                if spokenBefore { heardVoice = true }
            } else {
                recent.append(buffer)
                recentSeconds += seconds
                while held == .nothing, recentSeconds > Self.preroll, recent.count > 1 {
                    recentSeconds -= Double(recent.removeFirst().frameLength) / buffer.format.sampleRate
                }
                fed += seconds
                return
            }
        }
        guard let id = current, let line = lines[id] else { return }
        line.request.append(buffer)
        fed += seconds
        if voiced { silence = 0; heardVoice = true } else { silence += seconds }
        if (heardVoice && silence >= Self.pause) || fed - line.start >= Self.longest { end() }
    }

    private func begin(at start: Double) {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = drafts
        request.addsPunctuation = true
        request.taskHint = .dictation
        let id = nextID
        nextID += 1
        lines[id] = Line(request: request, start: max(0, start))
        if drafts { Gate.liveLine(1) }
        if role == .background { Gate.backgroundLine(1) }
        if role == .listen { Gate.meetingWaits(false) }
        current = id
        silence = 0
        heardVoice = false
        lines[id]?.task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            self?.deliver(id, result, error)
        }
    }

    private func end() {
        guard let id = current else { return }
        current = nil
        lines[id]?.endAt = fed - silence
        lines[id]?.request.endAudio()
        silence = 0
        let wait = 10 + 2 * (fed - (lines[id]?.start ?? fed))
        DispatchQueue.global().asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self else { return }
            self.lock.withLock { self.close(id, text: nil, confidence: nil) }
        }
    }

    private func deliver(_ id: Int, _ result: SFSpeechRecognitionResult?, _ error: Error?) {
        lock.lock()
        defer { lock.unlock() }
        guard let line = lines[id] else { return }
        if let result {
            let text = result.bestTranscription.formattedString
            if result.isFinal {
                let segs = result.bestTranscription.segments
                var weighted = 0.0, chars = 0
                for s in segs where s.confidence > 0 {
                    weighted += Double(s.confidence) * Double(s.substring.count)
                    chars += s.substring.count
                }
                let end = segs.last.map { line.start + $0.timestamp + $0.duration }
                close(id, text: text, end: end, confidence: chars > 0 ? weighted / Double(chars) : nil)
                return
            }
            lines[id]?.draft = text
            let piece = Recognition.Piece(text: text, isFinal: false, start: line.start, end: fed, confidence: nil)
            if lines.keys.contains(where: { $0 < id }) { heldDraft = (id, piece) } else { out.yield(piece) }
        } else if let error {
            let ns = error as NSError
            if ns.domain == "kLSRErrorDomain" && ns.code == 201 {
                debugLog("legacy recognizer: Siri and Dictation are off")
                fail(Recognition.dictationOff)
                return
            }
            if !(ns.domain == "kAFAssistantErrorDomain" && [1110, 216].contains(ns.code)) {
                debugLog("legacy recognizer line \(id): \(ns.domain) \(ns.code) \(ns.localizedDescription)")
            }
            close(id, text: nil, confidence: nil)
        }
    }

    private func close(_ id: Int, text: String?, end: Double? = nil, confidence: Double?) {
        guard let line = lines.removeValue(forKey: id) else { return }
        if drafts { Gate.liveLine(-1) }
        if role == .background { Gate.backgroundLine(-1) }
        if drafts {
            debugLog(String(format: "legacy line %d: %.1f–%.1f s, %@, %d chars", id, line.start, line.endAt ?? fed,
                            text == nil ? "draft" : "final", (text ?? line.draft).count))
        }
        if current == id { current = nil }
        line.task?.cancel()
        let words = (text ?? line.draft).trimmingCharacters(in: .whitespacesAndNewlines)
        if !words.isEmpty {
            out.yield(.init(text: words, isFinal: true, start: line.start,
                            end: max(line.start, end ?? line.endAt ?? fed), confidence: confidence))
        }
        if let held = heldDraft, !lines.keys.contains(where: { $0 < held.id }) {
            heldDraft = nil
            if lines[held.id] != nil { out.yield(held.piece) }
        }
        if finished, lines.isEmpty {
            releaseSpeaker()
            out.finish()
            finishWaiter?.resume()
            finishWaiter = nil
        }
    }

    private func releaseSpeaker() {
        guard spoke else { return }
        spoke = false
        Gate.speaker(-1)
    }

    deinit { if spoke { Gate.speaker(-1) } }

    var backlog: Int { lock.withLock { lines.count } }

    func finalize(through seconds: Double) async throws {
        lock.withLock { end() }
    }

    func finish() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            lock.lock()
            finished = true
            if current == nil, held != .nothing {
                held = .nothing
                begin(at: fed - recentSeconds)
                for b in recent { lines[current!]?.request.append(b) }
                recent = []
                recentSeconds = 0
            }
            end()
            if lines.isEmpty {
                releaseSpeaker()
                out.finish()
                lock.unlock()
                cont.resume()
            } else {
                finishWaiter = cont
                lock.unlock()
            }
        }
    }

    func cancel() async {
        lock.withLock { fail(nil) }
    }

    private func fail(_ error: Error?) {
        finished = true
        releaseSpeaker()
        for line in lines.values { line.task?.cancel() }
        if drafts { Gate.liveLine(-lines.count) }
        if role == .background { Gate.backgroundLine(-lines.count) }
        if role == .listen { Gate.meetingWaits(false) }
        lines = [:]
        current = nil
        out.finish(throwing: error)
        finishWaiter?.resume()
        finishWaiter = nil
    }
}

// MARK: - Started late

final class DeferredStream: RecognitionStream, @unchecked Sendable {
    let format: AVAudioFormat
    let results: AsyncThrowingStream<Recognition.Piece, Error>
    private let lock = NSLock()
    private var pending: [AVAudioPCMBuffer] = []
    private var real: RecognitionStream?
    private var closed = false
    private var opening: Task<RecognitionStream?, Never>?
    private var forwarding: Task<Void, Never>?

    init(_ locale: String, drafts: Bool, format: AVAudioFormat) {
        self.format = format
        let (results, out) = AsyncThrowingStream.makeStream(of: Recognition.Piece.self)
        self.results = results
        opening = Task { [self] in
            do {
                let s = try await Recognition.start(locale, drafts: drafts, speaking: true)
                lock.withLock {
                    real = s
                    if !closed { for b in pending { s.append(b) } }
                    pending = []
                }
                forwarding = Task {
                    do {
                        for try await p in s.results { out.yield(p) }
                        out.finish()
                    } catch {
                        out.finish(throwing: error)
                    }
                }
                return s
            } catch {
                debugLog("recognizer start failed: \(error)")
                out.finish(throwing: error)
                return nil
            }
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.withLock {
            guard !closed else { return }
            if let real { real.append(buffer) } else { pending.append(buffer) }
        }
    }

    func finalize(through seconds: Double) async throws {
        try await opening?.value?.finalize(through: seconds)
    }

    func finish() async {
        guard let s = await opening?.value else { return }
        lock.withLock { closed = true }
        await s.finish()
        await forwarding?.value
    }

    func cancel() async {
        lock.withLock { closed = true; pending = [] }
        await opening?.value?.cancel()
    }
}

// MARK: - The meeting record's recognizer

protocol RecordHearing: AnyObject, Sendable {
    var sentences: AsyncThrowingStream<(runs: [Recognition.Run], through: Double), Error> { get }
    func append(_ buffer: AVAudioPCMBuffer)
    func finalize(through seconds: Double) async throws
    func finish() async
    func cancel() async
}

@available(macOS 26, *)
final class RecordTrack: RecordHearing, @unchecked Sendable {
    let sentences: AsyncThrowingStream<(runs: [Recognition.Run], through: Double), Error>
    private let analyzer: SpeechAnalyzer
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let reader: Task<Void, Never>

    static func start(_ locale: String, format: AVAudioFormat) async throws -> RecordTrack {
        let t = SpeechTranscriber(locale: Locale(identifier: locale), transcriptionOptions: [],
                                  reportingOptions: [], attributeOptions: [.audioTimeRange])
        let analyzer = SpeechAnalyzer(modules: [t])
        try await analyzer.prepareToAnalyze(in: format)
        let (stream, input) = AsyncStream.makeStream(of: AnalyzerInput.self, bufferingPolicy: .unbounded)
        let me = RecordTrack(t, analyzer: analyzer, input: input)
        try await analyzer.start(inputSequence: stream)
        return me
    }

    private init(_ t: SpeechTranscriber, analyzer: SpeechAnalyzer, input: AsyncStream<AnalyzerInput>.Continuation) {
        self.analyzer = analyzer
        self.input = input
        let (sentences, out) = AsyncThrowingStream.makeStream(of: (runs: [Recognition.Run], through: Double).self)
        self.sentences = sentences
        reader = Task {
            do {
                for try await r in t.results where r.isFinal {
                    let runs = Self.runs(r.text, r.range)
                    if !runs.isEmpty { out.yield((runs, CMTimeGetSeconds(r.range.end))) }
                }
                out.finish()
            } catch {
                out.finish(throwing: error)
            }
        }
    }

    static func runs(_ text: AttributedString, _ range: CMTimeRange) -> [Recognition.Run] {
        var out: [Recognition.Run] = []
        for run in text.runs {
            let piece = String(text[run.range].characters)
            if let r = run.audioTimeRange {
                out.append(.init(text: piece, start: CMTimeGetSeconds(r.start), end: CMTimeGetSeconds(r.end)))
            } else if !out.isEmpty {
                out[out.count - 1].text += piece
            } else {
                let t = CMTimeGetSeconds(range.start)
                out.append(.init(text: piece, start: t, end: t))
            }
        }
        return out.filter { $0.start.isFinite && $0.end.isFinite }
    }

    func append(_ buffer: AVAudioPCMBuffer) { input.yield(AnalyzerInput(buffer: buffer)) }

    func finalize(through seconds: Double) async throws {
        try await analyzer.finalize(through: CMTime(seconds: seconds, preferredTimescale: 1000))
    }

    func finish() async {
        input.finish()
        do { try await analyzer.finalizeAndFinishThroughEndOfInput() } catch { debugLog("record track finish: \(error)") }
        await reader.value
    }

    func cancel() async {
        input.finish()
        await analyzer.cancelAndFinishNow()
    }
}

final class TeeStream: RecognitionStream, @unchecked Sendable {
    let live: RecognitionStream
    let record: RecordHearing
    var format: AVAudioFormat { live.format }
    var results: AsyncThrowingStream<Recognition.Piece, Error> { live.results }

    init(live: RecognitionStream, record: RecordHearing) {
        self.live = live
        self.record = record
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        live.append(buffer)
        record.append(buffer)
    }

    func finalize(through seconds: Double) async throws {
        try await live.finalize(through: seconds)
        do { try await record.finalize(through: seconds) } catch { debugLog("record track finalize: \(error)") }
    }

    func finish() async {
        async let a: Void = live.finish()
        async let b: Void = record.finish()
        _ = await (a, b)
    }

    func cancel() async {
        async let a: Void = live.cancel()
        async let b: Void = record.cancel()
        _ = await (a, b)
    }
}

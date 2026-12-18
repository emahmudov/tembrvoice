import AVFoundation
import CoreMedia
import Foundation
import Speech
import UniformTypeIdentifiers

@MainActor
protocol ImportSettings: AnyObject {
    var importLanguage: String { get }
    var speakerVoices: Bool { get }
    func resolvedTarget(source: String?) -> String
}

@MainActor
final class FileImporter: ObservableObject {
    struct Job: Equatable {
        let id: String
        let url: URL
        var lang: Lang? = nil
    }

    enum Phase: Equatable {
        case preparing, detecting, downloading(String), transcribing, translating
    }

    @Published private(set) var queue: [Job] = []
    @Published private(set) var current: Job?
    @Published private(set) var phase: Phase = .preparing
    @Published private(set) var heard = 0.0
    @Published private(set) var duration = 0.0
    @Published private(set) var toTranslate = 0
    @Published private(set) var untranslated = 0

    var hearFailures = 0

    var onFinished: ((_ sessionID: String) -> Void)?

    let store: SessionStore
    let settings: ImportSettings
    let translator: TranslationService
    let profiles: SpeakerProfileStore?
    private var task: Task<Void, Never>?
    private var analyzer: AnyObject?

    init(store: SessionStore, settings: ImportSettings, translator: TranslationService, profiles: SpeakerProfileStore?) {
        self.store = store
        self.settings = settings
        self.translator = translator
        self.profiles = profiles
    }

    var busy: Bool { current != nil }

    var progress: Double {
        if phase == .translating { return toTranslate > 0 ? Double(toTranslate - untranslated) / Double(toTranslate) : 1 }
        guard duration > 0 else { return 0 }
        return min(1, heard / duration)
    }

    nonisolated static func importable(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return type.conforms(to: .audio) || type.conforms(to: .movie) || type.conforms(to: .audiovisualContent)
    }

    @discardableResult
    func add(_ urls: [URL]) async -> [String] {
        var ids: [String] = []
        for url in urls where Self.importable(url) {
            let (date, length) = await Self.facts(url)
            let s = store.beginImport(file: url, recordedAt: date, duration: length)
            queue.append(Job(id: s.id, url: url))
            ids.append(s.id)
            debugLog("import: queued \(s.id) (\(Int(length)) s)")
        }
        next()
        return ids
    }

    func retry(_ id: String, lang: Lang? = nil) {
        guard let s = store.session(id), current?.id != id, !queue.contains(where: { $0.id == id }) else { return }
        let candidates = [s.sourcePath.map { URL(fileURLWithPath: $0) },
                          store.systemAudioURL(id), store.micAudioURL(id), store.roomAudioURL(id)].compactMap { $0 }
        guard let url = candidates.first(where: { FileManager.default.isReadableFile(atPath: $0.path) }) else {
            debugLog("retry: \(id) has no readable recording")
            return
        }
        if !s.lines.isEmpty || s.notes != nil { store.backupTranscript(id) }
        store.restartImport(id)
        queue.append(Job(id: id, url: url, lang: lang))
        next()
    }

    enum Status: Equatable {
        case queued(ahead: Int)
        case running
        case unfinished
    }

    func status(of s: Session) -> Status? {
        if current?.id == s.id { return .running }
        if let i = queue.firstIndex(where: { $0.id == s.id }) { return .queued(ahead: i + (current == nil ? 0 : 1)) }
        return s.importing == true ? .unfinished : nil
    }

    func cancel(_ id: String) {
        queue.removeAll { $0.id == id }
        guard current?.id == id else { return }
        task?.cancel()
        if #available(macOS 26, *), let a = analyzer as? SpeechAnalyzer { Task { await a.cancelAndFinishNow() } }
        if let s = analyzer as? RecognitionStream { Task { await s.cancel() } }
    }

    func cancelAll() {
        let ids = queue.map(\.id) + [current?.id].compactMap { $0 }
        ids.forEach(cancel)
    }

    // MARK: Running

    private func next() {
        guard current == nil, !queue.isEmpty else { return }
        let job = queue.removeFirst()
        current = job
        phase = .preparing
        heard = 0
        duration = 0
        untranslated = 0
        toTranslate = 0
        task = Task { [weak self] in
            await self?.run(job)
            guard let self else { return }
            self.current = nil
            self.analyzer = nil
            self.next()
        }
    }

    private func run(_ job: Job) async {
        let started = Date()
        let pcm = FileManager.default.temporaryDirectory.appendingPathComponent("\(Brand.slug)-import-\(job.id).caf")
        defer { try? FileManager.default.removeItem(at: pcm) }
        do {
            let gotAccess = job.url.startAccessingSecurityScopedResource()
            defer { if gotAccess { job.url.stopAccessingSecurityScopedResource() } }
            duration = try await Task.detached(priority: .userInitiated) { try await Self.extractAudio(job.url, to: pcm) }.value
        } catch {
            debugLog("import: \(job.id) can't read the file: \(error)")
            return
        }
        guard !Task.isCancelled, store.session(job.id) != nil else { return }

        var lang = job.lang ?? sourceLanguages[0]
        let named = job.lang ?? sourceLanguages.first { $0.locale == settings.importLanguage }
        if Recognition.cloudOnly { lang = named ?? lastLanguage } else if job.lang == nil { lang = await language(of: pcm) }
        guard !Task.isCancelled else { return }
        let target = settings.resolvedTarget(source: lang.code)
        debugLog("import: \(job.id) \(lang.locale) → \(target)")
        if Recognition.cloudOnly, !translator.ling.hearsAudio {
            debugLog("import: \(job.id) needs a Ling key")
            return
        }
        hearFailures = 0
        let heardTarget = settings.resolvedTarget(source: named?.code)

        do {
            if await Recognition.status(lang.locale) != .installed {
                try await Recognition.install(lang.locale) { _ in self.phase = .downloading(lang.name) }
            }
            guard !Task.isCancelled else { return }
            phase = .transcribing
            var n = 0
            var translations: [Task<Void, Never>] = []
            let voices = settings.speakerVoices ? ImportVoices(pcm: pcm, store: store, session: job.id, profiles: profiles) : nil
            defer { voices?.stop() }
            let add = { (sentences: [(text: String, t: Double)], end: Double, heard: String?, translation: String?) in
                let src = heard.flatMap { code in sourceLanguages.first { $0.code == code }?.code } ?? lang.code
                let to = heard == nil ? target : self.settings.resolvedTarget(source: src)
                let given = sentences.count == 1 && to == heardTarget ? translation : nil
                for (k, sentence) in sentences.enumerated() {
                    let text = HeardText.clean(sentence.text)
                    guard text.contains(where: \.isLetter) else { continue }
                    n += 1
                    let line = TranscriptLine(id: "f\(n)", t: max(0, sentence.t), speaker: "them",
                                              src: text, dst: src == to ? text : given, srcLang: src, dstLang: to)
                    self.store.append(line, to: job.id)
                    if line.dst == nil { translations.append(self.translate(line, session: job.id)) }
                    voices?.tag(line.id, from: line.t, to: k + 1 < sentences.count ? sentences[k + 1].t : end)
                }
            }
            if !Recognition.legacy, !Recognition.cloudOnly, Recognition.host == nil, #available(macOS 26, *) {
                let transcriber = SpeechTranscriber(locale: Locale(identifier: lang.locale), transcriptionOptions: [],
                                                    reportingOptions: [], attributeOptions: [.audioTimeRange])
                let file = try AVAudioFile(forReading: pcm)
                let analyzer = try await SpeechAnalyzer(inputAudioFile: file, modules: [transcriber], finishAfterFile: true)
                self.analyzer = analyzer
                for try await result in transcriber.results {
                    guard !Task.isCancelled, store.session(job.id) != nil else { break }
                    heard = CMTimeGetSeconds(result.range.end)
                    let pieces = result.text.runs.map { run in
                        (String(result.text[run.range].characters), run.audioTimeRange.map { CMTimeGetSeconds($0.start) })
                    }
                    add(Self.sentences(pieces, start: CMTimeGetSeconds(result.range.start)), CMTimeGetSeconds(result.range.end), nil, nil)
                }
                _ = analyzer
            } else {
                let hint = Recognition.cloudOnly ? named?.locale : lang.locale
                try await transcribeLegacy(pcm, locale: hint, session: job.id) { piece in
                    add(Self.sentences(Self.words(piece), start: piece.start), piece.end, piece.language, piece.translation)
                }
            }
            guard !Task.isCancelled, store.session(job.id) != nil else { return }
            if Recognition.cloudOnly, hearFailures > 0 {
                debugLog("import: \(job.id) \(hearFailures) stretches not heard, left unfinished")
                return
            }
            heard = duration
            phase = .translating
            for t in translations { await t.value }
            await voices?.finish()
            store.finishImport(job.id)
            debugLog(String(format: "import: %@ done, %d lines from %.0f s of audio in %.0f s", job.id, n, duration, Date().timeIntervalSince(started)))
            onFinished?(job.id)
        } catch {
            debugLog("import: \(job.id) failed: \(error)")
        }
    }

    private func transcribeLegacy(_ pcm: URL, locale: String?, session id: String,
                                  line: @escaping (Recognition.Piece) -> Void) async throws {
        let stream = Recognition.cloudOnly ? Recognition.cloudStream(locale)
            : try await Recognition.start(locale ?? sourceLanguages[0].locale, drafts: false, background: true)
        analyzer = stream
        let file = try AVAudioFile(forReading: pcm)
        let rate = file.processingFormat.sampleRate
        var fedSeconds = 0.0
        let reader = Task { @MainActor in
            do {
                for try await piece in stream.results where piece.isFinal {
                    line(piece)
                }
            } catch {
                debugLog("import: recognizer error \(error)")
            }
        }
        let conv = PCMConverter()
        let chunk = AVAudioFrameCount(rate / 10)
        while !Task.isCancelled, store.session(id) != nil {
            if LegacyStream.Gate.meetingBusy {
                try? await stream.finalize(through: fedSeconds)
                while LegacyStream.Gate.meetingBusy, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
            }
            guard let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk),
                  (try? file.read(into: buf, frameCount: chunk)) != nil, buf.frameLength > 0 else { break }
            if let c = conv.convert(buf, to: stream.format) { stream.append(c) }
            fedSeconds += Double(buf.frameLength) / rate
            heard = max(heard, fedSeconds - 10)
            while ((stream as? LegacyStream)?.backlog ?? (stream as? CloudStream)?.backlog ?? 0) > 2, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
        }
        if Task.isCancelled { await stream.cancel() } else { await stream.finish() }
        await reader.value
    }

    nonisolated static func words(_ piece: Recognition.Piece) -> [(String, Double?)] {
        var out: [(String, Double?)] = []
        var current = "", offset = 0
        let total = max(1, piece.text.count)
        func flush() {
            guard !current.isEmpty else { return }
            out.append((current, piece.start + (piece.end - piece.start) * Double(offset) / Double(total)))
            offset += current.count
            current = ""
        }
        for ch in piece.text {
            current.append(ch)
            if "。！？!?.".contains(ch) { flush() }
        }
        flush()
        return out
    }

    private var inFlight = 0
    private func translate(_ line: TranscriptLine, session id: String) -> Task<Void, Never> {
        untranslated += 1
        toTranslate += 1
        return Task { [weak self] in
            guard let self else { return }
            while self.inFlight >= 3 { try? await Task.sleep(for: .milliseconds(150)) }
            self.inFlight += 1
            defer { self.inFlight -= 1; self.untranslated -= 1 }
            guard !Task.isCancelled, self.store.session(id) != nil else { return }
            for attempt in 0..<3 {
                if let out = await self.translator.translate(line.src, source: line.srcLang, target: line.dstLang, kind: .file) {
                    self.store.setTranslation(in: id, lineID: line.id, out)
                    return
                }
                try? await Task.sleep(for: .seconds(attempt == 0 ? 5 : 15))
            }
        }
    }

    private var lastLanguage: Lang {
        let last = UserDefaults.standard.string(forKey: "lastDetected")
        return sourceLanguages.first { $0.locale == last } ?? sourceLanguages[0]
    }

    private func language(of pcm: URL) async -> Lang {
        if let fixed = sourceLanguages.first(where: { $0.locale == settings.importLanguage }) { return fixed }
        let langs = await Self.installed()
        guard langs.count > 1 else { return langs.first ?? sourceLanguages[0] }
        phase = .detecting
        guard let file = try? AVAudioFile(forReading: pcm) else { return langs[0] }
        let rate = file.processingFormat.sampleRate
        let clipFrames = AVAudioFrameCount(rate * 8)
        var scores: [String: Double] = [:]
        let starts = Set([0.15, 0.45, 0.75].map { min(AVAudioFramePosition(Double(file.length) * $0), max(0, file.length - AVAudioFramePosition(clipFrames))) })
        for start in starts.sorted() {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: clipFrames) else { continue }
            file.framePosition = start
            guard (try? file.read(into: buffer, frameCount: clipFrames)) != nil, buffer.frameLength > 0 else { continue }
            for c in await LanguageDetector.rank([buffer], candidates: langs) { scores[c.lang.locale, default: 0] += c.score }
        }
        debugLog("import: language scores \(scores.map { String(format: "%@=%.2f", $0.key, $0.value) }.sorted())")
        let best = scores.max { $0.value < $1.value }?.key
        return langs.first { $0.locale == best } ?? langs[0]
    }

    nonisolated static func sentences(_ pieces: [(String, Double?)], start: Double) -> [(text: String, t: Double)] {
        var out: [(text: String, t: Double)] = []
        var text = "", t: Double?
        for (piece, at) in pieces {
            if t == nil, !piece.trimmingCharacters(in: .whitespaces).isEmpty { t = at }
            text += piece
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let last = trimmed.last, "。！？!?.".contains(last), trimmed.filter(\.isLetter).count >= 8 {
                out.append((trimmed, t ?? out.last?.t ?? start))
                text = ""
                t = nil
            }
        }
        let rest = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rest.isEmpty { out.append((rest, t ?? out.last?.t ?? start)) }
        return out
    }

    nonisolated static func installed() async -> [Lang] {
        var out: [Lang] = []
        for lang in sourceLanguages where await Recognition.status(lang.locale) == .installed {
            out.append(lang)
        }
        return out
    }

    // MARK: Files

    nonisolated static func facts(_ url: URL) async -> (Date, Double) {
        let asset = AVURLAsset(url: url)
        let length = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
        var date: Date?
        if let item = try? await asset.load(.creationDate) { date = (try? await item.load(.dateValue)) ?? nil }
        if date == nil { date = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate }
        return (date ?? Date(), length.isFinite ? length : 0)
    }

    nonisolated static func extractAudio(_ url: URL, to out: URL) async throws -> Double {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw NSError(domain: Brand.label("import"), code: 1, userInfo: [NSLocalizedDescriptionKey: "no sound track"])
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? NSError(domain: Brand.label("import"), code: 2) }
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        try? FileManager.default.removeItem(at: out)
        let file = try AVAudioFile(forWriting: out, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        var frames: AVAudioFramePosition = 0
        while let sample = output.copyNextSampleBuffer() {
            if Task.isCancelled { reader.cancelReading(); throw CancellationError() }
            let n = AVAudioFrameCount(CMSampleBufferGetNumSamples(sample))
            guard n > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: n) else { continue }
            buffer.frameLength = n
            let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(n), into: buffer.mutableAudioBufferList)
            guard status == noErr else { continue }
            try file.write(from: buffer)
            frames += AVAudioFramePosition(n)
        }
        if reader.status == .failed { throw reader.error ?? NSError(domain: Brand.label("import"), code: 3) }
        return Double(frames) / 16_000
    }
}

@MainActor
final class ImportVoices {
    private let tagger = SpeakerTagger()
    private let file: AVAudioFile?
    private var on = true

    init(pcm: URL, store: SessionStore, session id: String, profiles: SpeakerProfileStore?) {
        file = try? AVAudioFile(forReading: pcm)
        tagger.profiles = profiles
        tagger.onVoice = { [weak self, weak store] line, voice in
            guard self?.on == true else { return }
            store?.setVoice(in: id, lineID: line, voice)
        }
        tagger.onProfile = { [weak self, weak store] line, voice, match in
            guard self?.on == true else { return }
            store?.setVoice(in: id, lineID: line, voice)
            store?.setVoiceProfile(id, voice: voice, ref: match.ref)
        }
        tagger.onSuggestion = { [weak self, weak store] line, voice, match in
            guard self?.on == true else { return }
            store?.setVoice(in: id, lineID: line, voice)
            store?.setVoiceSuggestion(id, voice: voice, match.ref)
        }
    }

    func tag(_ lineID: String, from start: Double, to end: Double) {
        guard let file, let samples = Self.read(file, from: start, to: min(end, start + Voiceprints.maxSeconds)) else { return }
        tagger.tag(lineID: lineID, samples: samples)
    }

    func finish() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            tagger.voice(of: []) { _ in c.resume() }
        }
    }

    func stop() { on = false }

    nonisolated static func read(_ file: AVAudioFile, from start: Double, to end: Double) -> [Float]? {
        let rate = file.processingFormat.sampleRate
        let first = AVAudioFramePosition(max(0, start) * rate)
        let last = min(file.length, AVAudioFramePosition(max(0, end) * rate))
        guard last > first, let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(last - first)) else { return nil }
        file.framePosition = first
        var out: [Float] = []
        out.reserveCapacity(Int(last - first))
        while file.framePosition < last {
            guard (try? file.read(into: buf, frameCount: AVAudioFrameCount(last - file.framePosition))) != nil,
                  buf.frameLength > 0, let d = buf.floatChannelData else { break }
            out.append(contentsOf: UnsafeBufferPointer(start: d[0], count: Int(buf.frameLength)))
        }
        return out.isEmpty ? nil : out
    }
}

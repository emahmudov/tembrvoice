import AVFoundation
import Foundation

// MARK: - What went wrong at Google

enum LiveTrouble: Error, Equatable {
    case noKey, key, region, quota
    case stopped(String)

    init(reason: String) {
        let r = reason.lowercased()
        if r.contains("location is not supported") {
            self = .region
        } else if r.contains("api key") || r.contains("api_key") {
            self = .key
        } else if r.contains("quota") || r.contains("resource_exhausted") || r.contains("rate limit") {
            self = .quota
        } else {
            self = .stopped(reason)
        }
    }

    var message: String {
        switch self {
        case .noKey: "Add your Google key to read what they say."
        case .key: "Google didn't accept your key. Replace it in Settings."
        case .region: "Google doesn't offer its live translation in your country."
        case .quota: "Your Google key has reached its limit. Tembr tries again in 30 seconds."
        case .stopped: "The connection to Google was lost. Trying again…"
        }
    }

    func retry(attempt: Int) -> Double? {
        switch self {
        case .noKey, .key, .region: nil
        case .quota: 30
        case .stopped: attempt <= 1 ? 0.5 : min(30, pow(2, Double(attempt - 1)))
        }
    }
}

// MARK: - Two streams of text become lines

struct LiveLines {
    struct Line: Equatable {
        var heard: String
        var said: String
    }

    static let soonest = 0.8, lag = 1.1, slowest = 3.0, finished = 1.5

    private(set) var heard = ""
    private(set) var said = ""
    private var arrivals: [(count: Int, at: Double)] = []
    private var runHeard = 0, runSaid = 0
    private var allHeard = 0, allSaid = 0

    var isEmpty: Bool { heard.isEmpty && said.isEmpty }

    mutating func hear(_ text: String, at: Double) {
        heard += text
        arrivals.append((heard.count, at))
        runHeard += Self.letters(text)
    }

    mutating func say(_ text: String, at: Double) -> Line? {
        said += text
        runSaid += Self.letters(text)
        return cut(at)
    }

    mutating func flush() -> Line? {
        let line = Line(heard: Self.trim(heard), said: Self.trim(said))
        if runHeard >= 20, runSaid >= 20 {
            allHeard += runHeard
            allSaid += runSaid
        }
        (heard, said, arrivals, runHeard, runSaid) = ("", "", [], 0, 0)
        return line.heard.isEmpty && line.said.isEmpty ? nil : line
    }

    private mutating func cut(_ now: Double) -> Line? {
        guard let end = Self.lineEnd(said) else { return nil }
        let head = String(said.prefix(end))
        func heardBy(_ t: Double) -> Double { Double(Self.letters(String(heard.prefix(arrivals.last { $0.at <= t }?.count ?? 0)))) }
        let split = Self.partner(in: heard, size: Double(Self.letters(head)) / ratio, time: heardBy(now - Self.lag),
                                 oldest: heardBy(now - Self.slowest), newest: heardBy(now - Self.soonest), complete: now - (arrivals.last?.at ?? now) >= Self.finished)
        let line = Line(heard: Self.trim(String(heard.prefix(split))), said: Self.trim(head))
        heard = String(heard.dropFirst(split))
        said = String(said.dropFirst(end))
        arrivals = arrivals.compactMap { $0.count > split ? ($0.count - split, $0.at) : nil }
        return line
    }

    private var ratio: Double {
        if allHeard >= 40 { return min(6, max(0.15, Double(allSaid) / Double(allHeard))) }
        return Self.density(said) / Self.density(heard)
    }

    // MARK: Pure

    static func density(_ text: String) -> Double {
        for u in text.unicodeScalars {
            switch u.value {
            case 0x0590...0x08FF: return 0.74
            case 0x0900...0x0DFF: return 0.54
            case 0x0E00...0x109F, 0x1780...0x17FF: return 0.75
            case 0x3040...0x9FFF: return 0.4
            case 0xAC00...0xD7AF: return 0.47
            default: continue
            }
        }
        return 1
    }

    static func lineEnd(_ text: String) -> Int? {
        let cjk = HeardText.isCJK(text)
        let shortest = cjk ? 6 : 3, long = cjk ? 60 : 26, enough = cjk ? 24 : 12
        if let end = HeardText.sentenceEnds(text).last(where: { HeardText.size(String(text.prefix($0))) >= shortest }) { return end }
        guard HeardText.size(text) >= long else { return nil }
        return HeardText.clauseEnds(text).last { HeardText.size(String(text.prefix($0))) >= enough }
            ?? (HeardText.size(text) >= long + enough ? HeardText.wordStarts(text).last : nil)
    }

    static func partner(in text: String, size: Double, time: Double, oldest: Double, newest: Double, complete: Bool) -> Int {
        var seen = 0
        let count = [0] + text.map { c -> Int in
            if c.isLetter || c.isNumber { seen += 1 }
            return seen
        }
        func off(_ at: Int, _ want: Double) -> Double { abs(Double(count[at]) - want) }
        func cost(_ at: Int) -> Double {
            off(at, size) + 2 * max(0, oldest - Double(count[at])) + (Double(count[at]) > newest ? size * 0.35 : 0)
        }
        if let end = HeardText.sentenceEnds(text).min(by: { cost($0) < cost($1) }), off(end, size) <= max(10, size * 0.5) { return end }
        let want = (size + time) / 2
        if let end = HeardText.clauseEnds(text).min(by: { off($0, want) < off($1, want) }), off(end, want) <= max(6, want * 0.35) { return end }
        if complete || Double(seen) <= want { return text.count }
        return HeardText.wordStarts(text).min { off($0, want) < off($1, want) } ?? text.count
    }

    private static func letters(_ text: String) -> Int { text.reduce(0) { $0 + ($1.isLetter || $1.isNumber ? 1 : 0) } }
    private static func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

// MARK: - Subtitles by Google

protocol LiveLink: AnyObject, Sendable {
    func append(_ buffer: AVAudioPCMBuffer)
    func close()
}

extension LiveInterpreter: LiveLink {}

final class LiveSubtitles: RecognitionStream, @unchecked Sendable {
    typealias Open = @Sendable (_ plain: Bool, _ onEvent: @escaping @MainActor (LiveInterpreter.Event) -> Void) -> LiveLink

    static let threshold: Float = 0.004
    static let onset = 0.06, preroll = 0.5
    static let tail = 2.5, quiet = 1.8, firstText = 5.0, patience = 9.0
    static let keepAlive = 50.0, leaveWithin = 30.0, lag = 1.2
    static let muteAfter = 4.0, muteLetters = 20, replay = 8.0
    static let unanswered = 12.0, shortestSession = 10.0

    let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false)!
    let results: AsyncThrowingStream<Recognition.Piece, Error>
    private let out: AsyncThrowingStream<Recognition.Piece, Error>.Continuation
    private let queue = DispatchQueue(label: Brand.label("subtitles"), qos: .userInitiated)
    private let open: Open
    private let now: @Sendable () -> Double

    private var link: LiveLink?
    private var linkID = 0
    private var lines = LiveLines()
    private var language: String?
    private var over = false
    private var streaming = false
    private var gotText = false
    private var leaveBy: Double?
    private var plain = false
    private var muteSince: Double?
    private var recent: [AVAudioPCMBuffer] = []
    private var recentSeconds = 0.0
    private var fed = 0.0, silence = 0.0, voiced = 0.0, lineStart = 0.0
    private var held: [AVAudioPCMBuffer] = []
    private var heldSeconds = 0.0
    private var textAt = 0.0, sentAt = 0.0, fedAt = 0.0, answeredAt = 0.0, connectedAt = 0.0
    private var timer: DispatchSourceTimer?

    init(now: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }, open: @escaping Open) {
        self.open = open
        self.now = now
        (results, out) = AsyncThrowingStream.makeStream(of: Recognition.Piece.self)
        queue.async { self.connect() }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    convenience init(key: String, from: Lang, target: String, terms: [String]) {
        self.init { plain, onEvent in
            LiveInterpreter(auth: .key(key), from: from, target: target, terms: terms, plain: plain) { _, event in onEvent(event) }
        }
    }

    // MARK: In

    func append(_ buffer: AVAudioPCMBuffer) { queue.async { self.feed(buffer) } }
    func finalize(through seconds: Double) async throws { queue.sync {} }

    func finish() async {
        queue.sync {
            guard !over else { return }
            if let line = lines.flush() { emit(line) }
            end()
        }
    }

    func cancel() async { queue.sync { end() } }

    private func feed(_ buffer: AVAudioPCMBuffer) {
        guard !over, buffer.frameLength > 0 else { return }
        let seconds = Double(buffer.frameLength) / format.sampleRate
        let loud = Self.level(buffer) >= Self.threshold
        fed += seconds
        fedAt = now()
        silence = loud ? 0 : silence + seconds
        guard !streaming else {
            send(buffer)
            keep(buffer)
            if let leaveBy, now() >= leaveBy { move() }
            if rested { pause() }
            return
        }
        held.append(buffer)
        heldSeconds += seconds
        while heldSeconds > Self.preroll, held.count > 1 { heldSeconds -= Double(held.removeFirst().frameLength) / format.sampleRate }
        voiced = loud ? voiced + seconds : max(0, voiced - seconds)
        if voiced >= Self.onset { resume() }
    }

    private var rested: Bool {
        guard silence >= Self.tail else { return false }
        return silence >= Self.patience || (gotText ? now() - textAt >= Self.quiet : silence >= Self.firstText)
    }

    private func resume() {
        streaming = true
        gotText = false
        textAt = now()
        answeredAt = now()
        lineStart = max(lineStart, fed - heldSeconds)
        muteSince = nil
        (recent, recentSeconds) = ([], 0)
        if link == nil { connect() }
        held.forEach { send($0); keep($0) }
        (held, heldSeconds, voiced) = ([], 0, 0)
    }

    private func keep(_ buffer: AVAudioPCMBuffer) {
        recent.append(buffer)
        recentSeconds += Double(buffer.frameLength) / format.sampleRate
        while recentSeconds > Self.replay, recent.count > 1 {
            recentSeconds -= Double(recent.removeFirst().frameLength) / format.sampleRate
        }
    }

    private func pause() {
        streaming = false
        if let line = lines.flush() { emit(line) }
        if leaveBy != nil { move() }
    }

    private func tick() {
        guard !over else { return }
        if streaming, link != nil, now() - answeredAt >= Self.unanswered {
            debugLog("subtitles: Google stopped answering")
            if let line = lines.flush() { emit(line) }
            end(throwing: LiveTrouble.stopped("Google stopped answering."))
            return
        }
        if streaming, now() - fedAt >= Self.tail + Self.quiet { pause() }
        if !streaming, let leaveBy, now() >= leaveBy { move() }
        if !streaming, link != nil, now() - sentAt >= Self.keepAlive { send(Self.hush(format)) }
    }

    private func send(_ buffer: AVAudioPCMBuffer) {
        sentAt = now()
        link?.append(buffer)
    }

    // MARK: The connection

    private func connect() {
        guard !over else { return }
        linkID += 1
        let id = linkID
        leaveBy = nil
        sentAt = now()
        connectedAt = now()
        answeredAt = now()
        link = open(plain) { [weak self] event in
            guard let self else { return }
            self.queue.async { self.take(event, from: id) }
        }
    }

    private func move() {
        if let line = lines.flush() { emit(line) }
        link?.close()
        connect()
        debugLog("subtitles: moved to a new session")
    }

    private func hearsOnly() -> Bool {
        guard !plain, lines.said.isEmpty else { return false }
        let since = muteSince ?? now()
        muteSince = since
        return now() - since >= Self.muteAfter && lines.heard.filter(\.isLetter).count >= Self.muteLetters
    }

    private func goPlain() {
        debugLog("subtitles: heard but not translated, going on without the hint")
        plain = true
        _ = lines.flush()
        link?.close()
        connect()
        recent.forEach(send)
    }

    private func take(_ event: LiveInterpreter.Event, from id: Int) {
        guard !over, id == linkID else { return }
        answeredAt = now()
        switch event {
        case .language(let code):
            language = LiveInterpreter.appCode(code)
        case .heard(let text):
            arrived()
            lines.hear(text, at: now())
            if hearsOnly() { goPlain() } else { draft() }
        case .said(let text):
            arrived()
            muteSince = .infinity
            if let line = lines.say(text, at: now()) { emit(line) }
            draft()
        case .voice:
            break
        case .leaving:
            let soonest = connectedAt + Self.shortestSession
            if streaming || now() < soonest { leaveBy = leaveBy ?? max(soonest, streaming ? now() + Self.leaveWithin : 0) } else { move() }
        case .closed(let reason):
            debugLog("subtitles: closed by the service: \(reason)")
            link = nil
            let trouble = LiveTrouble(reason: reason)
            if case .stopped = trouble, !streaming { return }
            if let line = lines.flush() { emit(line) }
            end(throwing: trouble)
        }
    }

    private func arrived() {
        gotText = true
        textAt = now()
    }

    // MARK: Out

    private func draft() {
        guard !lines.isEmpty else { return }
        out.yield(.init(text: lines.heard, isFinal: false, start: lineStart, end: fed, confidence: nil,
                        language: language, translation: lines.said))
    }

    private func emit(_ line: LiveLines.Line) {
        let end = max(lineStart, fed - Self.lag)
        out.yield(.init(text: line.heard.isEmpty ? line.said : line.heard, isFinal: true, start: lineStart, end: end, confidence: nil,
                        language: language, translation: line.said.isEmpty ? nil : line.said))
        lineStart = end
    }

    private func end(throwing error: Error? = nil) {
        guard !over else { return }
        over = true
        timer?.cancel()
        timer = nil
        link?.close()
        link = nil
        held = []
        out.finish(throwing: error)
    }

    // MARK: Sound

    private static func level(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let d = buffer.int16ChannelData?[0] else { return 0 }
        let n = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<n { let v = Float(d[i]) / 32768; sum += v * v }
        return (sum / Float(n)).squareRoot()
    }

    private static func hush(_ format: AVAudioFormat) -> AVAudioPCMBuffer {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1_600)!
        buffer.frameLength = 1_600
        memset(buffer.int16ChannelData![0], 0, 3_200)
        return buffer
    }
}

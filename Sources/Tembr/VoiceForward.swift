import AppKit
import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation
import os

// MARK: - Rules

enum VoiceForward {
    enum Mode: String { case auto, on, off }

    static func callApp(_ users: [MicUser]) -> MicUser? {
        let hearing = users.filter(CallApps.hears)
        return hearing.first { CallApps.known.contains($0.bundleID) } ?? hearing.first
    }

    static func wanted(callHears: Bool, mode: Mode, handsFree: Bool, micAllowed: Bool) -> Bool {
        guard micAllowed, !handsFree else { return false }
        switch mode {
        case .auto: return callHears
        case .on: return true
        case .off: return false
        }
    }

    static func warnsOnQuit(callListens: Bool, relaunching: Bool, systemQuit: Bool) -> Bool {
        callListens && !relaunching && !systemQuit
    }

    static let systemQuitReasons: Set<OSType> = [
        OSType(kAEQuitAll), OSType(kAEShutDown), OSType(kAERestart), OSType(kAEReallyLogOut),
        OSType(kAELogOut), OSType(kAEShowRestartDialog), OSType(kAEShowShutdownDialog),
    ]

    @MainActor static var quitBySystem: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventClass == AEEventClass(kCoreEventClass), event.eventID == AEEventID(kAEQuitApplication) else { return false }
        let keyword = AEKeyword(kAEQuitReason)
        let reason = event.attributeDescriptor(forKeyword: keyword) ?? event.paramDescriptor(forKeyword: keyword)
        return reason.map { systemQuitReasons.contains($0.enumCodeValue) } ?? false
    }
}

struct ForwardPause: Hashable, Sendable {
    let reason: String
    init(_ reason: String) { self.reason = reason }

    static let dictation = ForwardPause("dictation")
    static let soundTest = ForwardPause("the sound test")
}

struct ForwardHold: Equatable {
    static let tail: TimeInterval = 0.15
    static let pause: TimeInterval = 1.0

    var key = false
    var turn = false
    var turnOpen = false
    var paused = false
    var voiceUntil = Date.distantPast

    var reopens: Date { voiceUntil.addingTimeInterval(turnOpen ? Self.pause : Self.tail) }

    func holds(at now: Date) -> Bool { key || turn || paused || now < reopens }

    func timer(at now: Date) -> Date? { !key && !turn && !paused && now < reopens ? reopens : nil }

    func reason(at now: Date) -> String {
        if paused { return "held" }
        if key { return "held while the key is down" }
        if turn { return "held for the translation" }
        return now < reopens ? "held until the translation has played" : "your voice goes through"
    }
}

struct VoiceQueue: Equatable {
    static let lead: TimeInterval = 0.3
    private(set) var until = Date.distantPast
    private(set) var voiceUntil = Date.distantPast

    func empty(at now: Date) -> Bool { until < now }

    func padding(at now: Date) -> TimeInterval { max(0, Self.lead - until.timeIntervalSince(now)) }

    mutating func start(at now: Date) {
        until = now.addingTimeInterval(Self.lead)
        voiceUntil = until
    }

    mutating func add(_ seconds: TimeInterval, loud: Bool = true) {
        until += seconds
        if loud { voiceUntil = until }
    }

    mutating func played(at now: Date) {
        until = max(until, now)
        voiceUntil = max(voiceUntil, now)
    }

    mutating func delay(_ seconds: TimeInterval, at now: Date) {
        if until > now { until += seconds }
        if voiceUntil > now { voiceUntil += seconds }
    }

    mutating func flush() {
        until = .distantPast
        voiceUntil = .distantPast
    }
}

enum ForwardNotice {
    static let key = "forwardNoticeDone"

    static func pending(setupDone: Bool, _ defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: key) == nil, !setupDone { defaults.set(true, forKey: key) }
        return setupDone && !defaults.bool(forKey: key)
    }

    static func dismiss(_ defaults: UserDefaults = .standard) { defaults.set(true, forKey: key) }
}

struct ForwardRetry: Equatable {
    static let steady: TimeInterval = 30
    private(set) var failures = 0
    private(set) var at = Date.distantPast
    private(set) var devices = ""

    static func delay(after failures: Int) -> TimeInterval { failures < 2 ? 0 : min(60, 3 * pow(2, Double(failures - 2))) }

    func ready(at now: Date) -> Bool { now >= at }

    mutating func follow(_ devices: String) {
        guard devices != self.devices else { return }
        self.devices = devices
        reset()
    }

    mutating func failed(at now: Date) {
        failures += 1
        at = now.addingTimeInterval(Self.delay(after: failures))
    }

    mutating func reset() {
        failures = 0
        at = .distantPast
    }
}

struct ForwardWatch {
    static let hold: TimeInterval = 5
    private(set) var on = false
    private var lastHeard = Date.distantPast

    mutating func tick(hearing: Bool, at now: Date) -> Bool {
        if hearing {
            lastHeard = now
            on = true
        } else if on, now.timeIntervalSince(lastHeard) >= Self.hold {
            on = false
        }
        return on
    }
}

// MARK: - Jitter buffer

final class ForwardRing {
    struct Stats: Equatable {
        var fill: Int
        var target: Int
        var underruns: Int
        var slips: Int
        var resyncs: Int
        var largestWrite: Int
        var largestRead: Int
    }

    struct Sizes {
        private var now = 0
        private var before = 0
        private var least = Int.max
        private var leastBefore = Int.max
        var frames: Int { max(now, before) }
        var varies: Bool { min(least, leastBefore) < frames }
        mutating func add(_ n: Int) {
            now = max(now, n)
            least = min(least, n)
        }
        mutating func turn() {
            before = now
            now = 0
            leastBefore = least
            least = .max
        }
    }

    let rate: Double
    let capacity: Int
    private let data: UnsafeMutablePointer<Float>
    private var head = 0
    private(set) var count = 0
    private var target: Int
    private let base: Int
    private let margin: Int
    private let highest: Int
    private let slack: Int
    private let resyncAbove: Int
    private let bump: Int
    private let calmFrames: Int
    private var priming = true
    private var level = 0.0
    private(set) var gain: Float
    var open: Bool
    private let step: Float
    private var underruns = 0
    private var slips = 0
    private var resyncs = 0
    private var writes = Sizes()
    private var reads = Sizes()
    private var calm = 0

    init(rate: Double, target: Double = 0.008, margin: Double = 0.0015, highest: Double = 0.06,
         slack: Double = 0.001, capacity: Double = 0.5, ramp: Double = 0.015, calm: Double = 10, open: Bool = true) {
        self.rate = rate
        self.capacity = max(64, Int(rate * capacity))
        self.target = max(1, Int(rate * target))
        base = self.target
        self.margin = Int(rate * margin)
        self.highest = Int(rate * highest)
        self.slack = max(1, Int(rate * slack))
        resyncAbove = Int(rate * 0.04)
        bump = max(2, Int(rate * 0.002))
        calmFrames = max(1, Int(rate * calm))
        self.open = open
        gain = open ? 1 : 0
        step = Float(1 / max(1, rate * ramp))
        data = .allocate(capacity: self.capacity)
        data.initialize(repeating: 0, count: self.capacity)
    }

    deinit { data.deallocate() }

    var stats: Stats {
        Stats(fill: count, target: target, underruns: underruns, slips: slips, resyncs: resyncs,
              largestWrite: writes.frames, largestRead: reads.frames)
    }

    private var floor: Int { max(base, reads.frames + writes.frames + slack + margin) }
    private var ceiling: Int { max(highest, floor + highest / 3) }
    private var below: Int { max(slack, (writes.frames - min(reads.frames, writes.frames)) / 2) }
    private var above: Int {
        guard reads.varies else { return target + slack }
        return max(target + slack, target - below + min(writes.frames, reads.frames))
    }

    func restart() {
        priming = true
        reads = Sizes()
        calm = 0
        target = base
    }

    func write(_ src: UnsafePointer<Float>, frames: Int, stride: Int = 1) {
        guard frames > 0 else { return }
        writes.add(frames)
        for i in 0..<frames {
            if count == capacity {
                head = (head + 1) % capacity
                count -= 1
            }
            data[(head + count) % capacity] = src[i * stride]
            count += 1
        }
    }

    func read(into out: UnsafeMutablePointer<Float>, frames n: Int) {
        guard n > 0 else { return }
        reads.add(n)
        settle(n)
        if priming {
            guard count >= max(target, n) else {
                out.update(repeating: 0, count: n)
                return
            }
            priming = false
            if count > target { drop(count - target) }
            level = Double(count)
        }
        if count > target + max(resyncAbove, writes.frames + reads.frames) {
            drop(count - target)
            resyncs += 1
            level = Double(count)
        }
        level += (Double(count) - level) * 0.02
        var consume = n
        if level > Double(above), count > n {
            consume = n + 1
            level -= 1
            slips += 1
        } else if level < Double(target - below), n > 1 {
            consume = n - 1
            level += 1
            slips += 1
        }
        guard count >= consume else {
            let have = count
            copy(have, into: out)
            out.advanced(by: have).update(repeating: 0, count: n - have)
            drop(have)
            priming = true
            underruns += 1
            calm = 0
            target = min(ceiling, target + bump)
            shape(out, n)
            return
        }
        if consume == n + 1 {
            drop(1)
            copy(n, into: out)
            drop(n)
        } else if consume == n - 1 {
            out[0] = data[head]
            copy(n - 1, into: out.advanced(by: 1))
            drop(n - 1)
        } else {
            copy(n, into: out)
            drop(n)
        }
        shape(out, n)
    }

    private func settle(_ n: Int) {
        calm += n
        if calm >= calmFrames {
            calm = 0
            writes.turn()
            reads.turn()
            reads.add(n)
            target -= bump / 2
        }
        target = min(ceiling, max(target, floor))
    }

    private func copy(_ frames: Int, into out: UnsafeMutablePointer<Float>) {
        guard frames > 0 else { return }
        let first = min(frames, capacity - head)
        out.update(from: data.advanced(by: head), count: first)
        if frames > first { out.advanced(by: first).update(from: data, count: frames - first) }
    }

    private func drop(_ frames: Int) {
        let n = min(frames, count)
        head = (head + n) % capacity
        count -= n
    }

    private func shape(_ out: UnsafeMutablePointer<Float>, _ n: Int) {
        let want: Float = open ? 1 : 0
        if gain == want {
            if want == 0 { out.update(repeating: 0, count: n) }
            return
        }
        for i in 0..<n {
            gain = want > gain ? min(want, gain + step) : max(want, gain - step)
            out[i] *= gain
        }
    }
}

// MARK: - Clock

enum HostClock {
    static let ticksPerSecond: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return 1e9 * Double(info.denom) / Double(info.numer)
    }()

    static func seconds(_ ticks: UInt64) -> Double { Double(ticks) / ticksPerSecond }
    static var now: UInt64 { mach_absolute_time() }
}

// MARK: - Shared state between the two audio threads

final class ForwardPipe: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private let ring: ForwardRing
    private var lastWrite: UInt64 = 0
    private var lastRead: UInt64 = 0
    private var writes = 0
    private var reads = 0
    private var mark: (quiet: Int, at: Int, hostTime: UInt64?)?
    private var tone: Double?
    private static let scratchFrames = 16_384
    private let scratch = UnsafeMutablePointer<Float>.allocate(capacity: ForwardPipe.scratchFrames)

    init(rate: Double, open: Bool = true) { ring = ForwardRing(rate: rate, open: open) }

    deinit { scratch.deallocate() }

    var rate: Double { ring.rate }

    var open: Bool {
        get { lock.withLockUnchecked { ring.open } }
        set { lock.withLockUnchecked { ring.open = newValue } }
    }

    var stats: ForwardRing.Stats { lock.withLockUnchecked { ring.stats } }
    var lastInput: UInt64 { lock.withLockUnchecked { lastWrite } }
    var lastOutput: UInt64 { lock.withLockUnchecked { lastRead } }
    var callbacks: (writes: Int, reads: Int) { lock.withLockUnchecked { (writes, reads) } }

    func write(_ src: UnsafePointer<Float>, frames: Int, stride: Int, hostTime: UInt64) {
        lock.withLockUnchecked {
            lastWrite = HostClock.now
            writes += 1
            if var phase = tone, frames <= Self.scratchFrames {
                for i in 0..<frames {
                    scratch[i] = Float(0.05 * sin(phase))
                    phase += 2 * Double.pi * 440 / ring.rate
                }
                tone = phase.truncatingRemainder(dividingBy: 2 * Double.pi)
                ring.write(scratch, frames: frames)
                return
            }
            guard var m = mark, m.quiet > 0, frames <= Self.scratchFrames else {
                ring.write(src, frames: frames, stride: stride)
                return
            }
            scratch.update(repeating: 0, count: frames)
            if m.hostTime == nil, m.at >= 0, m.at < frames {
                scratch[m.at] = 0.5
                m.hostTime = hostTime + UInt64(Double(m.at) / ring.rate * HostClock.ticksPerSecond)
            }
            m.at -= frames
            m.quiet -= frames
            mark = m
            ring.write(scratch, frames: frames)
        }
    }

    func read(into out: UnsafeMutablePointer<Float>, frames: Int) {
        lock.withLockUnchecked {
            lastRead = HostClock.now
            reads += 1
            ring.read(into: out, frames: frames)
        }
    }

    func armMark(after seconds: Double, quiet: Double) {
        lock.withLockUnchecked { mark = (Int(quiet * ring.rate), Int(seconds * ring.rate), nil) }
    }

    func restartRing() {
        lock.withLockUnchecked { ring.restart() }
    }

    var testTone: Bool {
        get { lock.withLockUnchecked { tone != nil } }
        set { lock.withLockUnchecked { tone = newValue ? tone ?? 0 : nil } }
    }

    func takeMark() -> UInt64? {
        lock.withLockUnchecked {
            defer { mark = nil }
            return mark?.hostTime
        }
    }
}

// MARK: - Device helpers

enum DeviceInfo {
    static func uint32(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        return AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &value) == noErr ? value : nil
    }

    static func rate(_ device: AudioObjectID) -> Double? {
        var value: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &value) == noErr, value > 0 else { return nil }
        return value
    }

    @discardableResult
    static func setBufferFrames(_ device: AudioObjectID, _ frames: UInt32) -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyBufferFrameSizeRange,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var range = AudioValueRange()
        var size = UInt32(MemoryLayout<AudioValueRange>.size)
        var want = frames
        if AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &range) == noErr {
            want = UInt32(min(max(Double(frames), range.mMinimum), range.mMaximum))
        }
        addr.mSelector = kAudioDevicePropertyBufferFrameSize
        let status = AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &want)
        if status != noErr { debugLog("audio device \(device): buffer of \(want) frames refused (\(status))") }
        return status == noErr
    }

    static func bufferFrames(_ device: AudioObjectID) -> UInt32? { uint32(device, kAudioDevicePropertyBufferFrameSize) }

    static func firstStreamFormat(_ device: AudioObjectID, scope: AudioObjectPropertyScope) -> AudioStreamBasicDescription? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: scope,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr, size > 0 else { return nil }
        var streams = [AudioStreamID](repeating: 0, count: Int(size) / MemoryLayout<AudioStreamID>.size)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &streams) == noErr, let first = streams.first else { return nil }
        var format = AudioStreamBasicDescription()
        var fsize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var faddr = AudioObjectPropertyAddress(mSelector: kAudioStreamPropertyVirtualFormat, mScope: kAudioObjectPropertyScopeGlobal,
                                               mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(first, &faddr, 0, nil, &fsize, &format) == noErr else { return nil }
        return format
    }

    static func timing(_ device: AudioObjectID, scope: AudioObjectPropertyScope) -> String {
        let rate = rate(device) ?? 0
        func ms(_ frames: UInt32?) -> String {
            guard let frames, rate > 0 else { return "-" }
            return String(format: "%.1f", Double(frames) / rate * 1000)
        }
        let buffer = uint32(device, kAudioDevicePropertyBufferFrameSize)
        let safety = uint32(device, kAudioDevicePropertySafetyOffset, scope)
        let latency = uint32(device, kAudioDevicePropertyLatency, scope)
        return "\(Int(rate)) Hz, buffer \(buffer.map(String.init) ?? "-") (\(ms(buffer)) ms), safety \(ms(safety)) ms, latency \(ms(latency)) ms"
    }

    static func timingMS(_ device: AudioObjectID, scope: AudioObjectPropertyScope) -> (buffer: Double, safety: Double, latency: Double) {
        let rate = rate(device) ?? 48_000
        func ms(_ v: UInt32?) -> Double { Double(v ?? 0) / rate * 1000 }
        return (ms(uint32(device, kAudioDevicePropertyBufferFrameSize)), ms(uint32(device, kAudioDevicePropertySafetyOffset, scope)),
                ms(uint32(device, kAudioDevicePropertyLatency, scope)))
    }
}

// MARK: - Forwarder

final class VoiceForwarder: @unchecked Sendable {
    static func ioFrames(at rate: Double) -> UInt32 { UInt32(max(64, (rate * 256 / 48_000).rounded())) }

    private var pipe: ForwardPipe?
    private var proc: AudioDeviceIOProcID?
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?
    private var broken = false
    private var format: AVAudioFormat?
    private(set) var input: OutputDevice?
    private(set) var output: OutputDevice?
    private(set) var inputRate = 0.0
    private(set) var startedAt: Date?
    private(set) var outputSince: Date?
    private var buffers: [(device: AudioObjectID, frames: UInt32)] = []
    private var watching: (device: AudioObjectID, block: AudioObjectPropertyListenerBlock)?
    private static let watched = [kAudioDevicePropertyNominalSampleRate, kAudioDevicePropertyDeviceIsAlive]
    var onBroken: (() -> Void)?
    var onInputChanged: (() -> Void)?

    var running: Bool { pipe != nil }

    var open: Bool {
        get { pipe?.open ?? false }
        set { pipe?.open = newValue }
    }

    func serves(input: OutputDevice, output: OutputDevice) -> Bool {
        running && self.input?.uid == input.uid && self.output?.uid == output.uid
            && self.input?.id == input.id && self.output?.id == output.id
    }

    enum Problem: Equatable { case stopped, rateChanged, micStalled, outputStalled }

    var problem: Problem? {
        guard let pipe, let input, let engine, !broken, engine.isRunning else { return .stopped }
        if DeviceInfo.rate(input.id) != inputRate { return .rateChanged }
        let now = HostClock.now
        if let startedAt, Date().timeIntervalSince(startedAt) >= 2, HostClock.seconds(now &- pipe.lastInput) >= 1 { return .micStalled }
        if let outputSince, Date().timeIntervalSince(outputSince) >= 1, HostClock.seconds(now &- pipe.lastOutput) >= 0.5 { return .outputStalled }
        return nil
    }

    var healthy: Bool { problem == nil }

    var outputStalled: Bool {
        guard let pipe, let outputSince, Date().timeIntervalSince(outputSince) >= 1 else { return false }
        return broken || engine?.isRunning != true || HostClock.seconds(HostClock.now &- pipe.lastOutput) >= 0.5
    }

    func start(input: OutputDevice, output: OutputDevice, open: Bool) -> Bool {
        stop()
        guard let rate = DeviceInfo.rate(input.id),
              let format = DeviceInfo.firstStreamFormat(input.id, scope: kAudioObjectPropertyScopeInput),
              format.mFormatID == kAudioFormatLinearPCM, format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mBitsPerChannel == 32,
              let stereo = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false) else {
            debugLog("voice forward: \(input.name) has no usable input format")
            return false
        }
        let pipe = ForwardPipe(rate: rate, open: open)
        buffers = [input.id, output.id].compactMap { id in DeviceInfo.bufferFrames(id).map { (id, $0) } }
        DeviceInfo.setBufferFrames(input.id, Self.ioFrames(at: rate))
        DeviceInfo.setBufferFrames(output.id, Self.ioFrames(at: DeviceInfo.rate(output.id) ?? rate))

        guard let engine = makeOutput(pipe, format: stereo, to: output) else {
            restoreBuffers()
            return false
        }

        var id: AudioDeviceIOProcID?
        let made = AudioDeviceCreateIOProcIDWithBlock(&id, input.id, nil) { _, data, time, _, _ in
            let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: data))
            guard let first = list.first, let raw = first.mData else { return }
            let channels = max(1, Int(first.mNumberChannels))
            let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size / channels
            pipe.write(raw.assumingMemoryBound(to: Float.self), frames: frames, stride: channels, hostTime: time.pointee.mHostTime)
        }
        guard made == noErr, let id else {
            dropOutput(engine)
            restoreBuffers()
            debugLog("voice forward: microphone \(input.name) failed (\(made))")
            return false
        }
        let started = AudioDeviceStart(input.id, id)
        guard started == noErr else {
            AudioDeviceDestroyIOProcID(input.id, id)
            dropOutput(engine)
            restoreBuffers()
            debugLog("voice forward: microphone \(input.name) did not start (\(started))")
            return false
        }
        self.pipe = pipe
        self.proc = id
        self.engine = engine
        watch(input.id)
        self.input = input
        self.output = output
        self.format = stereo
        inputRate = rate
        broken = false
        startedAt = Date()
        outputSince = Date()
        debugLog("voice forward: \(input.name) → \(output.name), mic \(DeviceInfo.timing(input.id, scope: kAudioObjectPropertyScopeInput)); "
                 + "out \(DeviceInfo.timing(output.id, scope: kAudioObjectPropertyScopeOutput))")
        return true
    }

    func stop() {
        unwatch()
        if let proc, let input {
            AudioDeviceStop(input.id, proc)
            AudioDeviceDestroyIOProcID(input.id, proc)
        }
        proc = nil
        dropOutput(engine)
        restoreBuffers()
        engine = nil
        pipe = nil
        input = nil
        output = nil
        format = nil
        startedAt = nil
        outputSince = nil
        broken = false
    }

    private func watch(_ device: AudioObjectID) {
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.onInputChanged?() }
        for selector in Self.watched {
            var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
            AudioObjectAddPropertyListenerBlock(device, &addr, .main, block)
        }
        watching = (device, block)
    }

    private func unwatch() {
        guard let watching else { return }
        for selector in Self.watched {
            var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(watching.device, &addr, .main, watching.block)
        }
        self.watching = nil
    }

    private func restoreBuffers() {
        for b in buffers where DeviceInfo.bufferFrames(b.device).map({ $0 != b.frames }) ?? false {
            DeviceInfo.setBufferFrames(b.device, b.frames)
        }
        buffers = []
    }

    @discardableResult
    func restartOutput(_ why: String) -> Bool {
        guard let pipe, let output, let format else { return false }
        dropOutput(engine)
        pipe.restartRing()
        engine = makeOutput(pipe, format: format, to: output)
        broken = engine == nil
        outputSince = Date()
        debugLog("voice forward: output to \(output.name) \(engine == nil ? "could not restart" : "restarted") (\(why))")
        return engine != nil
    }

    private func makeOutput(_ pipe: ForwardPipe, format: AVAudioFormat, to output: OutputDevice) -> AVAudioEngine? {
        let engine = AVAudioEngine()
        let source = AVAudioSourceNode(format: format) { _, _, frames, list -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(list)
            guard let left = buffers[0].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            pipe.read(into: left, frames: Int(frames))
            for b in buffers.dropFirst() {
                b.mData?.assumingMemoryBound(to: Float.self).update(from: left, count: Int(frames))
            }
            return noErr
        }
        engine.attach(source)
        guard let unit = engine.outputNode.audioUnit else { return nil }
        var device = output.id
        let set = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                       &device, UInt32(MemoryLayout<AudioObjectID>.size))
        guard set == noErr else {
            debugLog("voice forward: could not send to \(output.name) (\(set))")
            return nil
        }
        engine.connect(source, to: engine.mainMixerNode, format: format)
        do {
            try engine.start()
        } catch {
            debugLog("voice forward: output to \(output.name) failed: \(error)")
            return nil
        }
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                                          queue: .main) { [weak self] _ in
            guard let self else { return }
            debugLog("voice forward: output configuration changed")
            self.broken = true
            self.onBroken?()
        }
        return engine
    }

    private func dropOutput(_ engine: AVAudioEngine?) {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine?.stop()
    }

    var summary: String {
        guard let pipe, let input, let output else { return "off" }
        let s = pipe.stats
        let ms = { (frames: Int) in String(format: "%.1f", Double(frames) / pipe.rate * 1000) }
        let calls = pipe.callbacks
        return "\(input.name) → \(output.name) open=\(pipe.open) fill \(ms(s.fill)) ms target \(ms(s.target)) ms "
            + "underruns \(s.underruns) slips \(s.slips) resyncs \(s.resyncs) in \(s.largestWrite) out \(s.largestRead) frames "
            + "callbacks \(calls.writes)/\(calls.reads) engine \(engine?.isRunning == true ? "running" : "stopped")"
            + " presentation \(String(format: "%.1f", (engine?.outputNode.presentationLatency ?? 0) * 1000)) ms"
    }

    var state: [String: Any] {
        guard let pipe, let input, let output else { return ["running": false] }
        let s = pipe.stats
        return ["running": true, "open": pipe.open, "input": input.name, "output": output.name, "rate": pipe.rate,
                "fillMs": Double(s.fill) / pipe.rate * 1000, "targetMs": Double(s.target) / pipe.rate * 1000,
                "underruns": s.underruns, "slips": s.slips, "resyncs": s.resyncs, "healthy": healthy]
    }

    func computedDelay() -> (total: Double, parts: String)? {
        guard let pipe, let input, let output else { return nil }
        let mic = DeviceInfo.timingMS(input.id, scope: kAudioObjectPropertyScopeInput)
        let out = DeviceInfo.timingMS(output.id, scope: kAudioObjectPropertyScopeOutput)
        let ring = Double(pipe.stats.target) / pipe.rate * 1000
        let total = mic.buffer + mic.safety + ring + out.buffer + out.safety + out.latency
        let parts = String(format: "mic buffer %.1f + mic safety %.1f + ring %.1f + out buffer %.1f + out safety %.1f + out latency %.1f ms",
                           mic.buffer, mic.safety, ring, out.buffer, out.safety, out.latency)
        return (total, parts)
    }

    func armMark(after seconds: Double, quiet: Double) { pipe?.armMark(after: seconds, quiet: quiet) }

    var testTone: Bool {
        get { pipe?.testTone ?? false }
        set { pipe?.testTone = newValue }
    }
    func takeMark() -> UInt64? { pipe?.takeMark() }
}

// MARK: - Listening to the virtual mic as a call app does

final class VirtualMicListener: @unchecked Sendable {
    typealias Stamps = [(index: Int, hostTime: UInt64)]
    private let lock = OSAllocatedUnfairLock()
    private let limit: Int
    private var samples: [Float]
    private var times: Stamps = []
    private var device = AudioObjectID(0)
    private var proc: AudioDeviceIOProcID?
    private(set) var rate = 48_000.0

    init(seconds: Double = 4) {
        limit = Int(seconds * 48_000 * 2)
        samples = []
        samples.reserveCapacity(limit)
        times.reserveCapacity(4096)
    }

    func start(_ id: AudioObjectID) -> Bool {
        device = id
        rate = DeviceInfo.rate(id) ?? 48_000
        let made = AudioDeviceCreateIOProcIDWithBlock(&proc, id, nil) { [weak self] _, data, time, _, _ in
            guard let self else { return }
            let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: data))
            guard let first = list.first, let raw = first.mData else { return }
            let channels = max(1, Int(first.mNumberChannels))
            let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size / channels
            let p = raw.assumingMemoryBound(to: Float.self)
            self.lock.withLockUnchecked {
                guard self.samples.count + frames <= self.limit else { return }
                self.times.append((self.samples.count, time.pointee.mHostTime))
                for i in 0..<frames { self.samples.append(p[i * channels]) }
            }
        }
        guard made == noErr, let proc else { return false }
        return AudioDeviceStart(id, proc) == noErr
    }

    func stop() -> (samples: [Float], times: Stamps) {
        if let proc {
            AudioDeviceStop(device, proc)
            AudioDeviceDestroyIOProcID(device, proc)
        }
        proc = nil
        var all: [Float] = []
        var stamps: Stamps = []
        lock.withLockUnchecked {
            all = self.samples
            stamps = self.times
        }
        return (all, stamps)
    }

    static func hostTime(of index: Int, times: Stamps, rate: Double) -> UInt64? {
        guard let block = times.last(where: { $0.index <= index }) else { return nil }
        return block.hostTime + UInt64(Double(index - block.index) / rate * HostClock.ticksPerSecond)
    }

    static func wav(_ samples: [Float], rate: Double) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + bytes); d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate) * 2); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(bytes)
        for s in samples {
            let v = Int16(max(-1, min(1, s)) * 32767)
            withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) }
        }
        return d
    }
}

// MARK: - Measuring

extension AppModel {
    func measureForwardDelay(times: Int) async {
        guard speak.forwarding, let out = speak.forwarder.output else {
            debugLog("forward delay: not forwarding, run forward:on first")
            return
        }
        var delays: [Double] = []
        for i in 1...max(1, times) {
            guard speak.forwardOpen else {
                debugLog("forward delay \(i): the voice is held for a translation, skipped")
                continue
            }
            let listener = VirtualMicListener(seconds: 2)
            guard listener.start(out.id) else {
                debugLog("forward delay: cannot listen to \(out.name)")
                return
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
            speak.forwarder.armMark(after: 0.1, quiet: 0.5)
            try? await Task.sleep(nanoseconds: 800_000_000)
            let got = listener.stop()
            guard let mark = speak.forwarder.takeMark() else {
                debugLog("forward delay \(i): the mark was not sent")
                continue
            }
            let rate = listener.rate
            let until = mark + UInt64(0.3 * HostClock.ticksPerSecond)
            var best: (value: Float, at: UInt64)?
            for (b, block) in got.times.enumerated() {
                let end = b + 1 < got.times.count ? got.times[b + 1].index : got.samples.count
                for k in block.index..<end {
                    let t = block.hostTime + UInt64(Double(k - block.index) / rate * HostClock.ticksPerSecond)
                    guard t >= mark, t < until else { continue }
                    let v = abs(got.samples[k])
                    if v > (best?.value ?? 0) { best = (v, t) }
                }
            }
            guard let best, best.value > 0.1 else {
                debugLog("forward delay \(i): the mark did not arrive")
                continue
            }
            let ms = HostClock.seconds(best.at - mark) * 1000
            delays.append(ms)
            debugLog(String(format: "forward delay %d: %.1f ms (peak %.2f)", i, ms, best.value))
        }
        let sorted = delays.sorted()
        let computed = speak.forwarder.computedDelay()
        guard !sorted.isEmpty else {
            debugLog("forward delay: nothing measured; computed \(computed.map { String(format: "%.1f ms (%@)", $0.total, $0.parts) } ?? "-")")
            return
        }
        debugLog(String(format: "forward delay: measured median %.1f ms, min %.1f, max %.1f over %d marks; computed %.1f ms (%@); %@",
                        sorted[sorted.count / 2], sorted[0], sorted[sorted.count - 1], sorted.count,
                        computed?.total ?? 0, computed?.parts ?? "-", speak.forwarder.summary))
    }

    func recordVirtualMic(seconds: Double, to path: String) async {
        guard let device = speak.outputDevice() else {
            debugLog("forward record: no virtual mic")
            return
        }
        let listener = VirtualMicListener(seconds: seconds + 1)
        guard listener.start(device.id) else {
            debugLog("forward record: cannot listen to \(device.name)")
            return
        }
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        let got = listener.stop()
        try? VirtualMicListener.wav(got.samples, rate: listener.rate).write(to: URL(fileURLWithPath: path))
        let step = max(1, Int(listener.rate / 10))
        var levels: [String] = []
        var i = 0
        while i < got.samples.count {
            let slice = got.samples[i..<min(i + step, got.samples.count)]
            let rms = (slice.reduce(0) { $0 + $1 * $1 } / Float(max(1, slice.count))).squareRoot()
            levels.append(rms > 0 ? String(format: "%.0f", 20 * log10(rms)) : "-inf")
            i += step
        }
        debugLog("forward record: \(got.samples.count) samples at \(Int(listener.rate)) Hz to \(path); dBFS per 100 ms: \(levels.joined(separator: " "))")
    }
}

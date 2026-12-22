import Foundation
import Testing
@testable import Tembr

@Suite struct VoiceForwardRingTests {
    private func feed(_ ring: ForwardRing, _ values: [Float], stride: Int = 1) {
        values.withUnsafeBufferPointer { ring.write($0.baseAddress!, frames: values.count / stride, stride: stride) }
    }

    private func take(_ ring: ForwardRing, _ n: Int) -> [Float] {
        var out = [Float](repeating: .nan, count: n)
        out.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, frames: n) }
        return out
    }

    private struct Run {
        var out: [Float] = []
        var fills: [Int] = []
        var produced = 0
        var slipsAtMark: Int?
    }

    private func stream(_ ring: ForwardRing, seconds: Double, inChunk: Int = 256, outChunk: Int = 256,
                        drift: Double = 0, offset: Double = 0.003, stallAt: Double? = nil,
                        stalls: [(at: Double, length: Double)] = [], mark: Double? = nil) -> Run {
        var run = Run()
        let rate = ring.rate
        let pauses = stalls + (stallAt.map { [(at: $0, length: 0.05)] } ?? [])
        var tIn = 0.0, tOut = offset
        while min(tIn, tOut) < seconds {
            if tIn <= tOut {
                if pauses.contains(where: { tIn >= $0.at && tIn < $0.at + $0.length }) {
                    tIn += Double(inChunk) / (rate * (1 + drift))
                    continue
                }
                let chunk = (0..<inChunk).map { Float(run.produced + $0 + 1) }
                feed(ring, chunk)
                run.produced += inChunk
                tIn += Double(inChunk) / (rate * (1 + drift))
            } else {
                if let mark, run.slipsAtMark == nil, tOut >= mark { run.slipsAtMark = ring.stats.slips }
                run.fills.append(ring.count)
                run.out += take(ring, outChunk)
                tOut += Double(outChunk) / rate
            }
        }
        return run
    }

    @Test func waitsForItsTargetThenPlaysTheVoiceInOrder() throws {
        let ring = ForwardRing(rate: 48_000)
        let run = stream(ring, seconds: 2)
        let s = ring.stats
        let start = try #require(run.out.firstIndex { $0 != 0 })
        #expect(start > 0)
        #expect(s.underruns == 0)
        #expect(s.resyncs == 0)
        #expect(s.target == 256 + 256 + 48 + 72)
        let played = Array(run.out[start...])
        var jumps = 0
        for i in 1..<played.count where played[i] - played[i - 1] != 1 { jumps += 1 }
        #expect(jumps <= s.slips)
        #expect(s.slips < 20)
    }

    @Test func aSteadyCallNeverRunsDryAndKeepsTheDelayLow() {
        for offset in [0.0005, 0.002, 0.004, 0.0052] {
            let ring = ForwardRing(rate: 48_000)
            let run = stream(ring, seconds: 10, offset: offset)
            let s = ring.stats
            #expect(s.underruns == 0, "offset \(offset)")
            #expect(s.resyncs == 0, "offset \(offset)")
            let late = run.fills.suffix(1000)
            #expect(Double(late.max()!) / 48_000 < 0.025, "offset \(offset): fill \(late.max()!)")
        }
    }

    @Test func clockDriftIsTakenUpOneSampleAtATime() {
        for drift in [0.001, -0.001, 0.0002, -0.0002] {
            let ring = ForwardRing(rate: 48_000)
            let run = stream(ring, seconds: 30, drift: drift)
            let s = ring.stats
            #expect(s.underruns == 0, "drift \(drift)")
            #expect(s.resyncs == 0, "drift \(drift)")
            #expect(s.slips > 0, "drift \(drift)")
            let late = run.fills.suffix(2000)
            #expect(abs(Double(late.reduce(0, +)) / Double(late.count) - Double(s.target)) < Double(256 + 48), "drift \(drift)")
        }
    }

    @Test func differentChunkSizesStillPlayWithoutGaps() {
        let ring = ForwardRing(rate: 48_000)
        _ = stream(ring, seconds: 20, inChunk: 512, outChunk: 128)
        #expect(ring.stats.underruns == 0)
        let slow = ForwardRing(rate: 16_000)
        _ = stream(slow, seconds: 20, inChunk: 160, outChunk: 171)
        #expect(slow.stats.underruns == 0)
        #expect(slow.stats.resyncs == 0)
    }

    @Test func holdingTheVoiceFadesItOutAndBackIn() {
        let ring = ForwardRing(rate: 48_000)
        let ones = [Float](repeating: 1, count: 256)
        func step() -> [Float] {
            feed(ring, ones)
            return take(ring, 256)
        }
        for _ in 0..<20 { _ = step() }
        #expect(step().allSatisfy { $0 == 1 })
        ring.open = false
        let fade = (0..<4).flatMap { _ in step() }
        #expect(fade.first! < 1 && fade.first! > 0.99)
        #expect(zip(fade, fade.dropFirst()).allSatisfy { $1 <= $0 })
        #expect(fade.last == 0)
        #expect(step().allSatisfy { $0 == 0 })
        ring.open = true
        let back = (0..<4).flatMap { _ in step() }
        #expect(back.first! > 0 && back.first! < 0.01)
        #expect(back.last == 1)
        #expect(zip(back, back.dropFirst()).allSatisfy { $1 >= $0 })
        #expect(ring.stats.underruns == 0)
    }

    @Test func aHeldVoiceStillMovesSoTheDelayStaysTheSame() {
        let ring = ForwardRing(rate: 48_000)
        ring.open = false
        _ = stream(ring, seconds: 5)
        let held = ring.count
        ring.open = true
        let more = stream(ring, seconds: 1)
        #expect(ring.stats.underruns == 0)
        #expect(abs(ring.count - held) < 600)
        #expect(more.out.suffix(1000).allSatisfy { $0 != 0 })
    }

    @Test func aStalledMicRefillsAndWaitsALittleLonger() {
        let ring = ForwardRing(rate: 48_000)
        let before = ring.stats.target
        let run = stream(ring, seconds: 3, stallAt: 1)
        let s = ring.stats
        #expect(s.underruns >= 1)
        #expect(s.target > max(before, 632))
        #expect(run.out.suffix(1000).allSatisfy { $0 != 0 })
    }

    @Test func theExtraDelayOfAStallGoesAwayAfterACalmSpell() {
        let ring = ForwardRing(rate: 48_000)
        _ = stream(ring, seconds: 3, stallAt: 1)
        let raised = ring.stats.target
        #expect(raised > 632)
        _ = stream(ring, seconds: 25)
        #expect(ring.stats.target == 632)
        #expect(ring.stats.underruns == 1)
    }

    @Test func manyShortStallsDoNotPileUpDelay() {
        let ring = ForwardRing(rate: 8_000)
        let steady = 43 + 43 + 8 + 12
        var stalls: [(at: Double, length: Double)] = []
        for i in 0..<30 { stalls.append((at: Double(i) * 20 + 5, length: 0.005 + Double(i % 6) * 0.005)) }
        let run = stream(ring, seconds: 600, inChunk: 43, outChunk: 43, stalls: stalls)
        #expect(ring.stats.underruns > 0)
        #expect(Double(ring.stats.target) / 8_000 < 0.025)
        #expect(Double(run.fills.suffix(2000).max()!) / 8_000 < 0.025)
        _ = stream(ring, seconds: 120, inChunk: 43, outChunk: 43)
        #expect(ring.stats.target == steady)
    }

    @Test func largeMicChunksPlayWithoutGaps() throws {
        for (rate, write, read) in [(16_000.0, 1024, 85), (16_000.0, 2048, 85), (24_000.0, 2048, 128), (48_000.0, 4096, 256)] {
            let ring = ForwardRing(rate: rate)
            let run = stream(ring, seconds: 20, inChunk: write, outChunk: read)
            let s = ring.stats
            let start = try #require(run.out.firstIndex { $0 != 0 })
            #expect(run.out[start...].allSatisfy { $0 != 0 }, "\(write) frames at \(rate) Hz")
            #expect(s.underruns == 0, "\(write) frames at \(rate) Hz")
            #expect(s.resyncs == 0, "\(write) frames at \(rate) Hz")
            let late = run.fills.suffix(1000)
            #expect(Double(late.reduce(0, +)) / Double(late.count) < Double(write + read), "\(write) frames at \(rate) Hz")
        }
    }

    @Test func unevenChunksDoNotSlipWithoutDrift() {
        for (rate, write, read) in [(16_000.0, 256, 85), (16_000.0, 1024, 85), (44_100.0, 470, 235), (48_000.0, 512, 128)] {
            let ring = ForwardRing(rate: rate)
            _ = stream(ring, seconds: 65, inChunk: write, outChunk: read)
            let s = ring.stats
            #expect(s.slips < 65, "\(write)/\(read) at \(rate) Hz: \(s.slips) slips")
            #expect(s.underruns == 0, "\(write)/\(read) at \(rate) Hz")
        }
    }

    @Test func unevenChunksStillFollowClockDrift() {
        for drift in [0.0005, -0.0005] {
            let ring = ForwardRing(rate: 16_000)
            let run = stream(ring, seconds: 180, inChunk: 256, outChunk: 85, drift: drift, mark: 120)
            let s = ring.stats
            let slips = s.slips - (run.slipsAtMark ?? 0)
            #expect(s.underruns == 0, "drift \(drift)")
            #expect(s.resyncs == 0, "drift \(drift)")
            #expect(abs(Double(slips) / 60 - 8) < 1, "drift \(drift): \(slips) slips")
            #expect(Double(run.fills.max()!) / 16_000 < 0.04, "drift \(drift)")
        }
    }

    @Test func aGateClosedFromTheStartLetsNothingThrough() {
        let ring = ForwardRing(rate: 48_000, open: false)
        let run = stream(ring, seconds: 1)
        #expect(run.out.allSatisfy { $0 == 0 })
        #expect(ring.gain == 0)
        ring.open = true
        let more = stream(ring, seconds: 1)
        #expect(more.out.suffix(1000).allSatisfy { $0 != 0 })
    }

    @Test func aRestartedOutputStartsAfreshWithoutExtraDelay() {
        let ring = ForwardRing(rate: 48_000)
        _ = stream(ring, seconds: 1)
        let steady = ring.stats.target
        for c in 0..<20 { feed(ring, (0..<256).map { Float(c * 256 + $0 + 1) }) }
        ring.restart()
        let run = stream(ring, seconds: 1)
        let s = ring.stats
        #expect(s.target == steady)
        #expect(s.resyncs == 0)
        #expect(run.fills.suffix(100).allSatisfy { $0 <= s.target + 256 })
        #expect(run.out.suffix(1000).allSatisfy { $0 != 0 })
    }

    @Test func aPileUpIsCutBackToTheTarget() {
        let ring = ForwardRing(rate: 48_000)
        for c in 0..<(14_336 / 256) { feed(ring, (0..<256).map { Float(c * 256 + $0 + 1) }) }
        let first = take(ring, 256)
        #expect(first.first! > 13_000)
        #expect(ring.count < 1_000)
    }

    @Test func aFullRingKeepsTheNewestVoice() {
        let ring = ForwardRing(rate: 1_000, capacity: 0.5)
        for c in 0..<14 { feed(ring, (0..<50).map { Float(c * 50 + $0) }) }
        #expect(ring.count == 500)
        #expect(take(ring, 1).first! >= 600)
    }

    @Test func aStereoMicGivesItsFirstChannel() {
        let ring = ForwardRing(rate: 48_000)
        for c in 0..<10 {
            let pairs: [Float] = (0..<256).flatMap { [Float(c * 256 + $0 + 1), Float(-1)] }
            feed(ring, pairs, stride: 2)
        }
        let out = take(ring, 256)
        #expect(out.allSatisfy { $0 > 0 })
        #expect(zip(out, out.dropFirst()).allSatisfy { $1 - $0 == 1 })
    }
}

@Suite struct VoiceForwardRuleTests {
    private let zoomOnBlackHole = MicUser(bundleID: "us.zoom.xos", name: "Zoom", state: .virtualMic)

    @Test func onlyACallAppOnTheVirtualMicCounts() {
        #expect(VoiceForward.callApp([zoomOnBlackHole])?.name == "Zoom")
        #expect(VoiceForward.callApp([MicUser(bundleID: "com.google.Chrome", name: "Google Chrome", state: .virtualMic)])?.name
            == "Google Chrome")
        #expect(VoiceForward.callApp([MicUser(bundleID: "us.zoom.xos", name: "Zoom", state: .otherMic("MacBook Pro Microphone"))]) == nil)
        #expect(VoiceForward.callApp([MicUser(bundleID: "us.zoom.xos", name: "Zoom", state: .idle)]) == nil)
        #expect(VoiceForward.callApp([MicUser(bundleID: "com.obsproject.obs-studio", name: "OBS", state: .virtualMic)]) == nil)
        #expect(VoiceForward.callApp([MicUser(bundleID: "com.obsproject.obs-studio", name: "OBS", state: .virtualMic),
                                      zoomOnBlackHole])?.name == "Zoom")
    }

    @Test func forwardingNeedsTheMicrophoneAndNoHandsFree() {
        #expect(VoiceForward.wanted(callHears: true, mode: .auto, handsFree: false, micAllowed: true))
        #expect(!VoiceForward.wanted(callHears: false, mode: .auto, handsFree: false, micAllowed: true))
        #expect(!VoiceForward.wanted(callHears: true, mode: .auto, handsFree: false, micAllowed: false))
        #expect(!VoiceForward.wanted(callHears: true, mode: .auto, handsFree: true, micAllowed: true))
        #expect(VoiceForward.wanted(callHears: false, mode: .on, handsFree: false, micAllowed: true))
        #expect(!VoiceForward.wanted(callHears: true, mode: .off, handsFree: false, micAllowed: true))
        #expect(!VoiceForward.wanted(callHears: false, mode: .on, handsFree: false, micAllowed: false))
    }

    @Test func yourVoiceGoesThroughOnlyWhenNothingIsBeingTranslated() {
        #expect(VoiceForward.open(phase: .idle, testing: false, playing: false))
        for phase in [SpeakEngine.Phase.listening, .translating, .speaking] {
            #expect(!VoiceForward.open(phase: phase, testing: false, playing: false))
        }
        #expect(!VoiceForward.open(phase: .idle, testing: true, playing: false))
        #expect(!VoiceForward.open(phase: .idle, testing: false, playing: true))
        #expect(!VoiceForward.open(phase: .idle, testing: false, playing: false, paused: true))
    }

    @Test func theMicOpensAtOnceAndClosesAfterTheCall() {
        var watch = ForwardWatch()
        let t0 = Date(timeIntervalSinceReferenceDate: 1_000)
        let steps: [(hearing: Bool, at: Double, on: Bool)] = [
            (false, 0, false), (true, 0, true), (false, 1, true), (false, 4.9, true), (true, 4.95, true),
            (false, 9.9, true), (false, 9.95, false), (false, 60, false), (true, 61, true),
        ]
        for step in steps {
            let on = watch.tick(hearing: step.hearing, at: t0 + step.at)
            #expect(on == step.on, "at \(step.at) s")
        }
    }

    @Test func audioBuffersStayNearFiveMillisecondsAtAnyRate() {
        #expect(VoiceForwarder.ioFrames(at: 48_000) == 256)
        #expect(VoiceForwarder.ioFrames(at: 44_100) == 235)
        #expect(VoiceForwarder.ioFrames(at: 24_000) == 128)
        #expect(VoiceForwarder.ioFrames(at: 16_000) == 85)
        #expect(VoiceForwarder.ioFrames(at: 8_000) == 64)
    }

    @Test func quittingWarnsOnlyDuringAForwardedCall() {
        #expect(VoiceForward.warnsOnQuit(forwarding: true, relaunching: false, systemQuit: false))
        #expect(!VoiceForward.warnsOnQuit(forwarding: false, relaunching: false, systemQuit: false))
        #expect(!VoiceForward.warnsOnQuit(forwarding: true, relaunching: true, systemQuit: false))
        #expect(!VoiceForward.warnsOnQuit(forwarding: true, relaunching: false, systemQuit: true))
        #expect(VoiceForward.systemQuitReasons.contains(OSType(kAEReallyLogOut)))
        #expect(VoiceForward.systemQuitReasons.contains(OSType(kAEShutDown)))
    }

    @MainActor @Test func otherFeaturesCanPauseTheForwardedVoice() {
        let speak = SpeakEngine(settings: AppSettings(), voiceMic: VoiceMic())
        let other = ForwardPause("other")
        #expect(speak.forwardOpen)
        speak.pauseForward(.dictation)
        #expect(!speak.forwardOpen)
        speak.pauseForward(.dictation)
        speak.pauseForward(other)
        #expect(speak.forwardPauses == [.dictation, other])
        speak.resumeForward(.dictation)
        #expect(!speak.forwardOpen)
        speak.resumeForward(other)
        #expect(speak.forwardOpen)
        speak.resumeForward(other)
        #expect(speak.forwardOpen)
        #expect(speak.forwardPauses.isEmpty)
    }

    @MainActor @Test func aSoundTestHoldsTheForwardedVoice() {
        let speak = SpeakEngine(settings: AppSettings(), voiceMic: VoiceMic())
        #expect(speak.forwardOpen)
        speak.probe = SpeakProbe()
        #expect(!speak.forwardOpen)
        speak.probe = nil
        #expect(speak.forwardOpen)
        #expect(!speak.forwarding)
    }
}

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

    private func converted(_ ring: ForwardRing, seconds: Double, outRate: Double, drift: Double = 0, warmUp: Double = 0) -> Run {
        var run = Run()
        let inChunk = Int(VoiceForwarder.ioFrames(at: ring.rate))
        let cycle = Double(VoiceForwarder.ioFrames(at: outRate)) / outRate
        let need = cycle * ring.rate
        var tIn = 0.0, tOut = 0.003, cycles = 0.0, sent = 0
        while min(tIn, tOut) < seconds {
            if tIn <= tOut {
                feed(ring, (0..<inChunk).map { Float(run.produced + $0 + 1) })
                run.produced += inChunk
                tIn += Double(inChunk) / (ring.rate * (1 + drift))
            } else {
                if run.slipsAtMark == nil, tOut >= warmUp { run.slipsAtMark = ring.stats.slips }
                cycles += 1
                let n = Int((cycles * need).rounded(.down)) - sent
                sent += n
                run.fills.append(ring.count)
                _ = take(ring, n)
                tOut += cycle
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

    @Test func aMicAtAnotherRateThanBlackHoleDoesNotSlipWithoutDrift() {
        for (mic, out) in [(16_000.0, 48_000.0), (22_050.0, 48_000.0), (32_000.0, 48_000.0), (44_100.0, 48_000.0),
                           (48_000.0, 44_100.0), (24_000.0, 48_000.0), (48_000.0, 48_000.0)] {
            let ring = ForwardRing(rate: mic)
            let run = converted(ring, seconds: 60, outRate: out, warmUp: 5)
            let s = ring.stats
            let slips = s.slips - (run.slipsAtMark ?? 0)
            #expect(slips == 0, "\(Int(mic)) Hz mic into BlackHole at \(Int(out)) Hz: \(slips) slips in 55 s")
            #expect(s.underruns == 0, "\(Int(mic)) Hz mic into BlackHole at \(Int(out)) Hz")
            #expect(s.resyncs == 0, "\(Int(mic)) Hz mic into BlackHole at \(Int(out)) Hz")
            let late = run.fills.suffix(5000)
            #expect(Double(late.reduce(0, +)) / Double(late.count) / mic < 0.02, "\(Int(mic)) Hz mic into BlackHole at \(Int(out)) Hz")
        }
    }

    @Test func clockDriftIsFollowedAtItsOwnRateWithoutRunningDry() {
        let cases: [(mic: Double, out: Double, drift: Double)] = [
            (44_100, 48_000, 0.00005), (44_100, 48_000, 0.0005), (44_100, 48_000, -0.0005), (16_000, 48_000, 0.0005),
            (16_000, 48_000, -0.0005), (48_000, 44_100, -0.0005), (48_000, 48_000, -0.0005), (48_000, 48_000, 0.0005),
            (24_000, 48_000, -0.0005), (48_000, 48_000, -0.00005),
        ]
        for c in cases {
            let ring = ForwardRing(rate: c.mic)
            let run = converted(ring, seconds: 160, outRate: c.out, drift: c.drift, warmUp: 40)
            let s = ring.stats
            let slips = Double(s.slips - (run.slipsAtMark ?? 0))
            let drifted = abs(c.drift) * c.mic * 120
            let name = "\(Int(c.mic)) Hz mic into BlackHole at \(Int(c.out)) Hz, drift \(c.drift)"
            #expect(s.underruns == 0, "\(name)")
            #expect(s.resyncs == 0, "\(name)")
            #expect(abs(slips - drifted) <= max(Double(VoiceForwarder.ioFrames(at: c.mic)), drifted * 0.1),
                    "\(name): \(slips) slips in 120 s for \(drifted) frames of drift")
            #expect(Double(run.fills.max()!) / c.mic < 0.04, "\(name)")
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

    @Test func onlyAnAppOnTheVirtualMicCounts() {
        #expect(VoiceForward.callApp([zoomOnBlackHole])?.name == "Zoom")
        #expect(VoiceForward.callApp([MicUser(bundleID: "com.google.Chrome", name: "Google Chrome", state: .virtualMic)])?.name
            == "Google Chrome")
        #expect(VoiceForward.callApp([MicUser(bundleID: "us.zoom.xos", name: "Zoom", state: .otherMic("MacBook Pro Microphone"))]) == nil)
        #expect(VoiceForward.callApp([MicUser(bundleID: "us.zoom.xos", name: "Zoom", state: .idle)]) == nil)
        #expect(VoiceForward.callApp([MicUser(bundleID: "com.obsproject.obs-studio", name: "OBS", state: .virtualMic)]) == nil)
        #expect(VoiceForward.callApp([MicUser(bundleID: "com.obsproject.obs-studio", name: "OBS", state: .virtualMic),
                                      zoomOnBlackHole])?.name == "Zoom")
        #expect(VoiceForward.callApp([MicUser(bundleID: "com.example.notes", name: "Notes Taker", state: .virtualMic),
                                      zoomOnBlackHole])?.name == "Zoom")
        #expect(VoiceForward.callApp([MicUser(bundleID: "com.google.Chrome", name: "Google Chrome", state: .virtualMic),
                                      zoomOnBlackHole])?.name == "Zoom")
        #expect(VoiceForward.callApp([MicUser(bundleID: "com.example.notes", name: "Notes Taker", state: .virtualMic)])?.name
            == "Notes Taker")
    }

    @Test func callAppsOffTheKnownListGetYourVoiceToo() {
        let apps = ["com.tdesktop.Telegram", "ru.keepcoder.Telegram", "com.tencent.xinWeChat", "org.whispersystems.signal-desktop",
                    "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary", "org.chromium.Chromium",
                    "com.microsoft.edgemac.Beta", "com.microsoft.edgemac.Canary", "org.mozilla.firefoxdeveloperedition",
                    "org.mozilla.nightly", "ru.yandex.desktop.yandex-browser", "com.operasoftware.OperaGX", "com.kagi.kagimacOS",
                    "com.duckduckgo.macos.browser", "com.hnc.DiscordPTB", "com.hnc.DiscordCanary", "jp.naver.line.mac",
                    "com.kakao.KakaoTalkMac", "im.riot.app", "com.apple.SafariTechnologyPreview", "com.example.new-call-app"]
        for id in apps {
            #expect(VoiceForward.callApp([MicUser(bundleID: id, name: id, state: .virtualMic)])?.bundleID == id, "\(id)")
            #expect(VoiceForward.callApp([MicUser(bundleID: id, name: id, state: .otherMic("MacBook Pro Microphone"))]) == nil, "\(id)")
        }
    }

    @Test func recordersAndAudioToolsNeverGetYourVoice() {
        let tools = ["com.obsproject.obs-studio", "com.lihaoyun6.QuickRecorder", "org.audacityteam.audacity", "org.audacityteam.audacity4",
                     "com.rogueamoeba.audiohijack", "com.rogueamoeba.Loopback", "com.rogueamoeba.soundsource", "com.rogueamoeba.Fission",
                     "com.timpler.screenstudio", "pl.maketheweb.cleanshotx", "com.loom.desktop", "com.loom.desktop.native",
                     "com.ableton.live", "com.cockos.reaper", "com.adobe.PremierePro.25", "com.techsmith.camtasia2023",
                     "com.TechSmith.Snagit2024", "net.telestream.screenflow10", "net.telestream.wirecast", "com.descript.beachcube",
                     "com.streamlabs.slobs", "com.elgato.WaveLink", "com.elgato.WaveLink3", "com.ocenaudio",
                     "com.goodsnooze.MacWhisper", "so.cap.desktop", "tv.tella.Tella", "com.soniox.sonioxdesktop", "org.parakeetai.ParakeetAI"]
        for id in tools {
            #expect(CallApps.isRecorder(id), "\(id)")
            #expect(VoiceForward.callApp([MicUser(bundleID: id, name: id, state: .virtualMic)]) == nil, "\(id)")
        }
        for id in ["us.zoom.xos", "com.tdesktop.Telegram", "com.google.Chrome.canary", "com.apple.Safari", "com.tinyspeck.slackmacgap"] {
            #expect(!CallApps.isRecorder(id), "\(id)")
        }
        #expect(CallApps.known.filter(CallApps.isRecorder).isEmpty)
        for id in ["com.electron.wispr-flow", "com.gizmolabs.openwhispr", "com.pais.handy"] {
            #expect(VoiceForward.callApp([MicUser(bundleID: id, name: id, state: .virtualMic)])?.bundleID == id, "\(id)")
        }
        let apple = ["com.apple.QuickTimePlayerX", "com.apple.VoiceMemos", "com.apple.garageband10", "com.apple.logic10", "com.apple.FinalCut"]
        let users = MicUsers.merge(readers: apple.map { .init(bundleID: $0, inputs: [7]) }, running: Dictionary(uniqueKeysWithValues: apple.map { ($0, $0) }),
                                   virtualMic: 7, deviceName: { _ in "BlackHole 2ch" }, ownBundleID: "com.example.ownapp")
        #expect(users.isEmpty)
    }

    @Test func aCallAppOnAnotherMicIsAProblemUnlessAnotherCallAppHearsTembr() {
        let mac = MicUser.State.otherMic("MacBook Pro Microphone")
        let teamsOnMac = MicUser(bundleID: "com.microsoft.teams2", name: "Microsoft Teams", state: mac)
        let zoomOnMac = MicUser(bundleID: "us.zoom.xos", name: "Zoom", state: mac)
        let chromeOnMac = MicUser(bundleID: "com.google.Chrome", name: "Google Chrome", state: mac)
        let telegram = MicUser(bundleID: "com.tdesktop.Telegram", name: "Telegram", state: .virtualMic)
        let obs = MicUser(bundleID: "com.obsproject.obs-studio", name: "OBS", state: .virtualMic)
        let staleTab = MicUser(bundleID: "com.google.Chrome", name: "Google Chrome", state: .virtualMic)
        let safari = MicUser(bundleID: "com.apple.Safari", name: "Safari", state: .virtualMic)
        let transcriber = MicUser(bundleID: "com.example.transcriber", name: "Transcriber", state: .virtualMic)
        let notes = MicUser(bundleID: "com.example.notes", name: "Notes Taker", state: mac)
        #expect(CallApps.unheard([teamsOnMac]) == teamsOnMac)
        #expect(CallApps.unheard([teamsOnMac, telegram]) == nil)
        #expect(CallApps.unheard([teamsOnMac, obs]) == teamsOnMac)
        #expect(CallApps.unheard([notes]) == nil)
        #expect(CallApps.unheard([MicUser(bundleID: "us.zoom.xos", name: "Zoom", state: .idle)]) == nil)
        #expect(CallApps.unheard([zoomOnMac, staleTab]) == zoomOnMac)
        #expect(CallApps.unheard([zoomOnMac, transcriber]) == zoomOnMac)
        #expect(CallApps.unheard([chromeOnMac, zoomOnMac]) == zoomOnMac)
        #expect(CallApps.unheard([chromeOnMac, MicUser(bundleID: "us.zoom.xos", name: "Zoom", state: .virtualMic)]) == nil)
        #expect(CallApps.unheard([chromeOnMac, safari]) == nil)
        #expect(CallApps.unheard([chromeOnMac, transcriber]) == chromeOnMac)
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

    @Test func eachReasonHoldsTheVoiceAndOnlyThePlaybackTailEndsOnItsOwn() {
        let now = Date(timeIntervalSinceReferenceDate: 5_000)
        #expect(!ForwardHold().holds(at: now))
        #expect(ForwardHold(key: true).holds(at: now))
        #expect(ForwardHold(turn: true).holds(at: now))
        #expect(ForwardHold(paused: true).holds(at: now))
        let playing = ForwardHold(voiceUntil: now + 1)
        #expect(playing.holds(at: now + 1 + ForwardHold.tail - 0.001))
        #expect(!playing.holds(at: now + 1 + ForwardHold.tail))
        #expect(playing.timer(at: now) == now + 1 + ForwardHold.tail)
        #expect(ForwardHold(key: true, voiceUntil: now + 1).timer(at: now) == nil)
        #expect(ForwardHold(voiceUntil: now - 1).timer(at: now) == nil)
        let open = ForwardHold(turnOpen: true, voiceUntil: now + 1)
        #expect(open.holds(at: now + 1 + ForwardHold.pause - 0.001))
        #expect(!open.holds(at: now + 1 + ForwardHold.pause))
        #expect(open.timer(at: now) == now + 1 + ForwardHold.pause)
    }

    private func held(_ turn: LiveTurn?, _ queue: VoiceQueue, at now: Date) -> Bool {
        ForwardHold(turn: turn?.awaiting == true, turnOpen: turn != nil, voiceUntil: queue.voiceUntil).holds(at: now)
    }

    private struct Played {
        var back: Date?
        var voiceEnd = Date.distantPast
        var done: Date?
        var through: [Date] = []
        var leads: [TimeInterval] = []
        var opened: [Date] = []
    }

    private func play(_ chunks: String, firstAt: Double, release: Double, heard: [Double] = [], at t0: Date) -> Played {
        var played = Played()
        var turn: LiveTurn? = LiveTurn(from: "az", to: "en", started: t0)
        var queue = VoiceQueue()
        var next = 0
        var words = heard.map { t0 + $0 }
        let arrivals = Array(chunks).enumerated().map { (at: t0 + firstAt + Double($0.offset) * 0.25, loud: $0.element == "L") }
        func hold(at now: Date) -> ForwardHold {
            let listening = now < t0 + release + 0.25
            return ForwardHold(key: now < t0 + release, turn: listening || turn?.awaiting == true, turnOpen: turn != nil,
                               voiceUntil: queue.voiceUntil)
        }
        var step = 0
        while step < 4_000 {
            let now = t0 + Double(step) * 0.01
            step += 1
            while turn != nil {
                let due = next < arrivals.count && arrivals[next].at <= now ? arrivals[next].at : nil
                if let word = words.first, word <= now, word <= due ?? word {
                    turn?.heardAt = words.removeFirst()
                    continue
                }
                guard due != nil else { break }
                let chunk = arrivals[next]
                next += 1
                if queue.empty(at: chunk.at) {
                    guard chunk.loud else { continue }
                    queue.start(at: chunk.at)
                    played.leads.append(queue.until.timeIntervalSince(chunk.at))
                } else if chunk.loud, !hold(at: chunk.at).holds(at: chunk.at) {
                    played.through.append(chunk.at)
                    queue.add(queue.padding(at: chunk.at), loud: false)
                    played.leads.append(queue.until.timeIntervalSince(chunk.at))
                }
                queue.add(0.25, loud: chunk.loud)
                guard chunk.loud else { continue }
                if turn?.firstVoice == nil { turn?.firstVoice = chunk.at }
                if turn?.pressVoice == nil { turn?.pressVoice = chunk.at }
                turn?.lastVoice = chunk.at
            }
            if now >= t0 + release + 0.25, turn?.released == nil { turn?.released = t0 + release }
            if step % 10 == 0, let t = turn, t.done(at: now) {
                turn = nil
                played.done = now
            }
            let open = !hold(at: now).holds(at: now)
            if open, played.back == nil { played.opened.append(now) }
            if open, played.back == nil { played.back = now } else if !open { played.back = nil }
            if played.done != nil, open { break }
        }
        played.voiceEnd = queue.voiceUntil
        return played
    }

    @Test func yourVoiceComesBackASecondAfterTheTranslationNotOnTheTurnTimer() throws {
        let t0 = Date(timeIntervalSinceReferenceDate: 30_000)
        let chunks = String(repeating: ".", count: 8) + String(repeating: "L", count: 22) + String(repeating: ".", count: 12)
        let played = play(chunks, firstAt: 1.9, release: 6, heard: [0.6, 1.4, 2.5, 3.6, 4.8, 5.9], at: t0)
        let back = try #require(played.back)
        let done = try #require(played.done)
        #expect(played.through.isEmpty)
        #expect(played.opened.count == 1)
        #expect(abs(back.timeIntervalSince(played.voiceEnd) - ForwardHold.pause) < 0.02)
        #expect(back < done)
        #expect(played.leads.count == 1 && played.leads.allSatisfy { $0 >= VoiceQueue.lead - 0.001 })
    }

    @Test func aPauseInsideOneTranslationKeepsYourVoiceHeld() throws {
        let t0 = Date(timeIntervalSinceReferenceDate: 40_000)
        for quiet in [1, 2, 3, 4, 5] {
            let chunks = "...." + String(repeating: "L", count: 16) + String(repeating: ".", count: quiet) + "LLLLLL" + String(repeating: ".", count: 12)
            let played = play(chunks, firstAt: 1.9, release: 4.5, at: t0)
            #expect(played.through.isEmpty, "\(quiet) quiet chunks")
            let back = try #require(played.back)
            #expect(abs(back.timeIntervalSince(played.voiceEnd) - ForwardHold.pause) < 0.02, "\(quiet) quiet chunks")
        }
    }

    @Test func aLongerPauseLetsYourVoiceThroughButNeverOverTheTranslation() {
        let t0 = Date(timeIntervalSinceReferenceDate: 50_000)
        let chunks = "...." + String(repeating: "L", count: 16) + String(repeating: ".", count: 6) + "LLLLLL" + String(repeating: ".", count: 12)
        let played = play(chunks, firstAt: 1.9, release: 4.5, at: t0)
        #expect(played.through.count == 1)
        #expect(played.leads.count == 2 && played.leads.allSatisfy { $0 >= VoiceQueue.lead - 0.001 })
        var queue = VoiceQueue()
        queue.start(at: t0)
        queue.add(0.25, loud: false)
        #expect(abs(queue.padding(at: t0 + 0.5) - 0.25) < 1e-9)
        #expect(queue.padding(at: t0) == 0)
    }

    @Test func onePartMoreAfterAPauseKeepsTheRoomOutUntilItsTranslation() throws {
        let t0 = Date(timeIntervalSinceReferenceDate: 55_000)
        for quiet in [12, 15, 18] {
            let chunks = "LLLL" + String(repeating: ".", count: quiet) + "LLLLLL" + String(repeating: ".", count: 12)
            let played = play(chunks, firstAt: 1.9, release: 5.5, heard: [0.6, 0.9, 4.4, 4.9, 5.3], at: t0)
            #expect(played.through.isEmpty, "\(quiet) quiet chunks")
            #expect(played.opened.count == 1, "\(quiet) quiet chunks")
            let back = try #require(played.back)
            #expect(abs(back.timeIntervalSince(played.voiceEnd) - ForwardHold.pause) < 0.02, "\(quiet) quiet chunks")
            let before = play(chunks, firstAt: 1.9, release: 5.5, at: t0)
            #expect(before.through.count == 1 && before.opened.count == 2, "\(quiet) quiet chunks")
        }
    }

    @Test func wordsThatAreNeverTranslatedHoldTheRoomOnlyUntilTheTurnEnds() throws {
        let t0 = Date(timeIntervalSinceReferenceDate: 57_000)
        let played = play("LLLL" + String(repeating: ".", count: 30), firstAt: 1.9, release: 5.5, heard: [0.6, 0.9, 4.4, 4.9], at: t0)
        let back = try #require(played.back)
        let done = try #require(played.done)
        #expect(played.opened.count == 1)
        #expect(abs(back.timeIntervalSince(done)) < 0.001)
        #expect(abs(done.timeIntervalSince(t0 + 5.5) - LiveTurn.quiet) < 0.1)
    }

    @Test func aRestartedOutputMovesWhatIsStillQueued() {
        let t0 = Date(timeIntervalSinceReferenceDate: 60_000)
        var queue = VoiceQueue()
        queue.start(at: t0)
        queue.add(1)
        queue.add(0.5, loud: false)
        queue.delay(0.2, at: t0 + 1)
        #expect(queue.voiceUntil == t0 + VoiceQueue.lead + 1 + 0.2)
        #expect(queue.until == t0 + VoiceQueue.lead + 1.5 + 0.2)
        queue.delay(0.2, at: t0 + 10)
        #expect(queue.until == t0 + VoiceQueue.lead + 1.5 + 0.2)
        var empty = VoiceQueue()
        empty.delay(1, at: t0)
        #expect(empty.until == .distantPast)
    }

    @Test func aFailedRestartDropsWhatWasQueuedInsteadOfPlayingItLate() {
        let t0 = Date(timeIntervalSinceReferenceDate: 61_000)
        var queue = VoiceQueue()
        queue.start(at: t0)
        queue.add(2)
        #expect(ForwardHold(turnOpen: true, voiceUntil: queue.voiceUntil).holds(at: t0 + 1))
        queue.flush()
        queue.delay(0.05, at: t0 + 1)
        #expect(queue.empty(at: t0 + 1))
        #expect(queue.voiceUntil == .distantPast)
        #expect(!ForwardHold(turnOpen: true, voiceUntil: queue.voiceUntil).holds(at: t0 + 1))
    }

    @Test func aBurstAfterTheReleaseKeepsYourVoiceHeldUntilItHasPlayed() {
        let t0 = Date(timeIntervalSinceReferenceDate: 10_000)
        var turn = LiveTurn(from: "az", to: "en")
        var queue = VoiceQueue()
        turn.released = t0
        #expect(held(turn, queue, at: t0 + 0.2))
        let burst = t0 + 0.3
        #expect(queue.empty(at: burst))
        queue.start(at: burst)
        for _ in 0..<30 { queue.add(0.1) }
        turn.firstVoice = burst
        turn.pressVoice = burst
        turn.lastVoice = burst
        let played = burst + VoiceQueue.lead + 3
        #expect(turn.done(at: burst + LiveTurn.quiet))
        #expect(held(nil, queue, at: burst + LiveTurn.quiet))
        #expect(held(nil, queue, at: played + ForwardHold.tail - 0.01))
        #expect(!held(nil, queue, at: played + ForwardHold.tail + 0.01))
    }

    @Test func aTranslationAtSpeakingPaceGivesYourVoiceBackSoonAfterItEnds() {
        let t0 = Date(timeIntervalSinceReferenceDate: 10_000)
        var turn = LiveTurn(from: "az", to: "en")
        var queue = VoiceQueue()
        var at = t0 - 1.5
        queue.start(at: at)
        turn.firstVoice = at
        turn.pressVoice = at
        while at < t0 + 0.95 {
            if at >= t0, turn.released == nil { turn.released = t0 }
            queue.add(0.1)
            turn.lastVoice = at
            at += 0.1
        }
        let played = queue.voiceUntil
        #expect(played > t0 + 1)
        #expect(held(turn, queue, at: played + ForwardHold.pause - 0.01))
        #expect(!held(turn, queue, at: played + ForwardHold.pause + 0.01))
        #expect(!turn.done(at: played + ForwardHold.pause + 0.01))
        #expect(!held(nil, queue, at: played + ForwardHold.tail + 0.01))
    }

    @Test func aLateChunkHoldsYourVoiceAgainBeforeItPlays() {
        let t0 = Date(timeIntervalSinceReferenceDate: 10_000)
        var turn = LiveTurn(from: "az", to: "en")
        var queue = VoiceQueue()
        turn.released = t0
        queue.start(at: t0)
        queue.add(0.5)
        turn.pressVoice = t0
        let late = queue.until + ForwardHold.pause + 0.4
        #expect(!held(turn, queue, at: late))
        #expect(queue.empty(at: late))
        queue.start(at: late)
        #expect(held(turn, queue, at: late))
        queue.add(0.4)
        #expect(held(turn, queue, at: late + VoiceQueue.lead + 0.4))
        #expect(VoiceQueue.lead >= 0.3)
    }

    @Test func yourVoiceStaysHeldUntilTheTranslationStartsOrTheTurnGivesUp() {
        let t0 = Date(timeIntervalSinceReferenceDate: 10_000)
        var turn = LiveTurn(from: "az", to: "en")
        let queue = VoiceQueue()
        #expect(!turn.awaiting)
        turn.released = t0
        #expect(held(turn, queue, at: t0 + LiveTurn.patience - 0.1))
        #expect(turn.done(at: t0 + LiveTurn.patience))
        #expect(!held(nil, queue, at: t0 + LiveTurn.patience))
        turn.firstVoice = t0 + 1
        turn.pressVoice = t0 + 1
        #expect(!turn.awaiting)
        turn.released = nil
        turn.pressVoice = nil
        #expect(!turn.awaiting)
        turn.released = t0 + 3
        #expect(turn.awaiting)
    }

    @Test func onlySoundIntoTheVirtualMicHoldsYourVoice() {
        #expect(SpeakEngine.playsIntoCall(OutputDevice(id: 1, uid: "BlackHole2ch_UID", name: "BlackHole 2ch")))
        #expect(!SpeakEngine.playsIntoCall(OutputDevice(id: 2, uid: "BuiltInSpeakerDevice", name: "MacBook Pro Speakers")))
        #expect(!SpeakEngine.playsIntoCall(nil))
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

    @Test func onlyPeopleWhoSetUpBeforeThisVersionSeeTheNoticeOnce() throws {
        let name = "tembr-notice-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(ForwardNotice.pending(setupDone: true, defaults))
        #expect(ForwardNotice.pending(setupDone: true, defaults))
        ForwardNotice.dismiss(defaults)
        #expect(!ForwardNotice.pending(setupDone: true, defaults))

        let fresh = "tembr-notice-test-\(UUID().uuidString)"
        let newUser = try #require(UserDefaults(suiteName: fresh))
        defer { newUser.removePersistentDomain(forName: fresh) }
        #expect(!ForwardNotice.pending(setupDone: false, newUser))
        #expect(!ForwardNotice.pending(setupDone: true, newUser))
    }

    @Test func turningOffPassMyVoiceStopsForwarding() {
        #expect(!VoiceForward.wanted(callHears: true, mode: .off, handsFree: false, micAllowed: true))
        #expect(VoiceForward.wanted(callHears: true, mode: .auto, handsFree: false, micAllowed: true))
    }

    @Test func restartsBackOffUntilForwardingRunsSteadily() {
        let t0 = Date(timeIntervalSinceReferenceDate: 20_000)
        var retry = ForwardRetry()
        #expect(retry.ready(at: t0))
        retry.failed(at: t0)
        #expect(retry.ready(at: t0))
        var waits: [TimeInterval] = []
        for _ in 0..<7 {
            retry.failed(at: t0)
            waits.append(retry.at.timeIntervalSince(t0))
        }
        #expect(waits == [3, 6, 12, 24, 48, 60, 60])
        #expect(!retry.ready(at: t0 + 59))
        #expect(retry.ready(at: t0 + 60))
        retry.reset()
        #expect(retry.failures == 0)
        #expect(retry.ready(at: t0))
    }

    @Test func anotherMicStartsAtOnceAfterFailures() {
        let t0 = Date(timeIntervalSinceReferenceDate: 25_000)
        var retry = ForwardRetry()
        retry.follow("AirPods > BlackHole")
        for _ in 0..<5 { retry.failed(at: t0) }
        #expect(!retry.ready(at: t0 + 1))
        retry.follow("AirPods > BlackHole")
        #expect(!retry.ready(at: t0 + 1))
        retry.follow("MacBook Pro Microphone > BlackHole")
        #expect(retry.ready(at: t0 + 1))
        #expect(retry.failures == 0)
    }

    @MainActor @Test func debugCommandsThatOpenTheMicAreForDevBuildsOnly() {
        let commands = ["forward:on", "forwardRecord:3=/tmp/x.wav", "forwardDelay:5", "forwardTone:on", "forwardPause", "forwardResume:debug",
                        "handsFreeDump:/tmp/x.raw", "voiceMicRun", "talkDown", "talkUp", "speakOut:/tmp/x.wav", "speakTest:voice",
                        "speakTestBegin", "speakTestEnd", "speakFile:/tmp/x.wav", "handsFree:on", "speakOn", "start", "mic:on",
                        "listenSource:room", "roomMic:auto", "voiceCloneFile:/tmp/x.wav", "dictateFile:/tmp/x.wav", "samplePlay",
                        "panelRender:/tmp/x.png", "talkKey:right"]
        for command in commands {
            #expect(AppModel.refusal(command, dev: false) != nil, "\(command)")
            #expect(AppModel.refusal(command, dev: true) == nil, "\(command)")
        }
        for command in ["ping", "state:build", "forwardState", "speakTestState", "micUsers"] {
            #expect(AppModel.refusal(command, dev: false) == nil, "\(command)")
        }
    }

    @Test func audioBuffersStayNearFiveMillisecondsAtAnyRate() {
        #expect(VoiceForwarder.ioFrames(at: 48_000) == 256)
        #expect(VoiceForwarder.ioFrames(at: 44_100) == 235)
        #expect(VoiceForwarder.ioFrames(at: 24_000) == 128)
        #expect(VoiceForwarder.ioFrames(at: 16_000) == 85)
        #expect(VoiceForwarder.ioFrames(at: 8_000) == 64)
    }

    @Test func quittingWarnsWheneverACallListensToTembr() {
        #expect(VoiceForward.warnsOnQuit(callListens: true, relaunching: false, systemQuit: false))
        #expect(!VoiceForward.warnsOnQuit(callListens: false, relaunching: false, systemQuit: false))
        #expect(!VoiceForward.warnsOnQuit(callListens: true, relaunching: true, systemQuit: false))
        #expect(!VoiceForward.warnsOnQuit(callListens: true, relaunching: false, systemQuit: true))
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

    @MainActor @Test func aRefusedPressNeverLetsYourVoiceThrough() {
        let settings = AppSettings()
        let was = (settings.speakEnabled, settings.listenSource)
        defer {
            settings.speakEnabled = was.0
            settings.listenSource = was.1
        }
        settings.speakEnabled = true
        settings.listenSource = "system"
        let speak = SpeakEngine(settings: settings, voiceMic: VoiceMic())
        var notices: [String] = []
        speak.onNotice = { notices.append($0) }
        speak.talkKey(down: true)
        speak.pressBegan()
        #expect(speak.phase == .idle)
        #expect(!speak.forwardOpen)
        speak.talkKey(down: false)
        speak.pressEnded()
        #expect(speak.forwardOpen)
        settings.listenSource = "room"
        speak.talkKey(down: true)
        speak.pressBegan()
        #expect(speak.phase == .idle)
        #expect(!speak.forwardOpen)
        speak.talkKey(down: false)
        #expect(speak.forwardOpen)
        #expect(notices.count == 2)
    }

    @MainActor @Test func theSoundTestHoldsYourVoiceOnlyFromItsPress() {
        let speak = SpeakEngine(settings: AppSettings(), voiceMic: VoiceMic())
        let probe = SpeakProbe()
        var presses = 0
        probe.onPress = {
            presses += 1
            speak.pauseForward(.soundTest)
        }
        speak.probe = probe
        #expect(speak.forwardOpen)
        speak.pressBegan()
        #expect(speak.phase == .idle)
        #expect(presses == 0)
        #expect(speak.forwardOpen)
        probe.pressed()
        #expect(presses == 1)
        #expect(probe.pressedAt != nil)
        #expect(!speak.forwardOpen)
        probe.pressed()
        #expect(presses == 1)
        speak.probe = nil
        #expect(!speak.forwardOpen)
        speak.resumeForward(.soundTest)
        #expect(speak.forwardOpen)
        #expect(!speak.forwarding)
    }
}

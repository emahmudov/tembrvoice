import Foundation
import Testing
@testable import Tembr

@Suite struct RoomTests {
    typealias In = RoomMicPlan.Input
    let builtIn = In(uid: "builtin", builtIn: true)
    let usb = In(uid: "usb")
    let airpods = In(uid: "airpods", bluetooth: true)
    let blackhole = In(uid: "blackhole", virtual: true)


    @Test func explicitPhoneWinsOverTheSystemDefault() {
        let phone = In(uid: "continuity-iphone")
        #expect(RoomMicPlan.pick(defaultUID: "builtin", inputs: [builtIn, phone],
                                preferredUID: phone.uid) == phone.uid)
    }

    @Test func explicitHeadsetIsHonoredForPersonalNotes() {
        #expect(RoomMicPlan.pick(defaultUID: "builtin", inputs: [builtIn, airpods],
                                preferredUID: airpods.uid) == airpods.uid)
    }

    @Test func missingOrVirtualPreferenceFallsBackSafely() {
        #expect(RoomMicPlan.pick(defaultUID: "usb", inputs: [builtIn, usb],
                                preferredUID: "missing-phone") == "usb")
        #expect(RoomMicPlan.pick(defaultUID: "builtin", inputs: [builtIn, blackhole],
                                preferredUID: blackhole.uid) == "builtin")
        #expect(RoomMicPlan.pick(defaultUID: nil, inputs: [],
                                preferredUID: "missing-phone") == nil)
    }

    @Test func keepsTheChosenMicrophone() {
        #expect(RoomMicPlan.pick(defaultUID: "usb", inputs: [builtIn, usb, airpods]) == "usb")
        #expect(RoomMicPlan.pick(defaultUID: "builtin", inputs: [builtIn, usb]) == "builtin")
    }

    @Test func skipsTheVirtualMicAndHeadsets() {
        #expect(RoomMicPlan.pick(defaultUID: "blackhole", inputs: [blackhole, airpods, builtIn]) == "builtin")
        #expect(RoomMicPlan.pick(defaultUID: "airpods", inputs: [airpods, usb, builtIn]) == "builtin")
        #expect(RoomMicPlan.pick(defaultUID: "airpods", inputs: [airpods, usb]) == "usb")
    }

    @Test func aHeadsetIsBetterThanNothing() {
        #expect(RoomMicPlan.pick(defaultUID: "blackhole", inputs: [blackhole, airpods]) == "airpods")
        #expect(RoomMicPlan.pick(defaultUID: nil, inputs: [blackhole]) == nil)
    }
}

@Suite struct VoiceGateTests {
    @Test func theMacsOwnAudioKeepsTheFixedLine() {
        var g = VoiceGate()
        let quiet = g.voiced(0.005), loud = g.voiced(0.02)
        #expect(!quiet)
        #expect(loud)
    }

    @Test func aQuietRoomHearsAQuietVoice() {
        var g = VoiceGate(adaptive: true)
        for i in 0..<120 { _ = g.voiced(i % 3 == 0 ? 0.002 : 0.006) }
        #expect(g.threshold < 0.006)
        let voice = g.voiced(0.006), noise = g.voiced(0.002)
        #expect(voice)
        #expect(!noise)
    }

    @Test func talkingOnAndOnKeepsTheRoomsFloor() {
        var g = VoiceGate(adaptive: true)
        for i in 0..<(30 * VoiceGate.blocksPerSecond) { _ = g.voiced(i % VoiceGate.blocksPerSecond == 0 ? 0.002 : 0.012) }
        #expect(g.threshold < 0.005)
    }

    @Test func aNoisyRoomNeverGoesAboveTheFixedLine() {
        var g = VoiceGate(adaptive: true)
        for _ in 0..<120 { _ = g.voiced(0.02) }
        #expect(g.threshold == VoiceGate.fixed)
    }
}

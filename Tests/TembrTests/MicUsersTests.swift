import Foundation
import Testing
@testable import Tembr

@Suite struct MicUsersTests {
    let virtual: UInt32 = 87
    let builtIn: UInt32 = 82
    let names: [UInt32: String] = [87: "BlackHole 2ch", 82: "MacBook Pro 麦克风"]

    @Test func helperProcessesBelongToTheirApp() {
        let running: Set<String> = ["com.google.Chrome", "com.apple.Safari", "us.zoom.xos"]
        #expect(MicUsers.owner(of: "com.google.Chrome.helper", running: running) == "com.google.Chrome")
        #expect(MicUsers.owner(of: "com.google.Chrome.helper.renderer", running: running) == "com.google.Chrome")
        #expect(MicUsers.owner(of: "us.zoom.xos", running: running) == "us.zoom.xos")
        #expect(MicUsers.owner(of: "com.apple.WebKit.GPU", running: running) == "com.apple.Safari")
        #expect(MicUsers.owner(of: "com.apple.WebKit.GPU", running: ["us.zoom.xos"]) == nil)
        #expect(MicUsers.owner(of: "org.example.tool", running: running) == nil)
        #expect(MicUsers.owner(of: "com.apple.WebKit.GPU", running: ["com.apple.SafariTechnologyPreview"]) == "com.apple.SafariTechnologyPreview")
        #expect(MicUsers.owner(of: "com.apple.WebKit.GPU", running: ["com.apple.Safari", "com.apple.SafariTechnologyPreview"]) == "com.apple.Safari")
        let canary: Set<String> = ["com.google.Chrome", "com.google.Chrome.canary"]
        #expect(MicUsers.owner(of: "com.google.Chrome.canary.helper", running: canary) == "com.google.Chrome.canary")
        #expect(MicUsers.owner(of: "com.google.Chrome.helper", running: canary) == "com.google.Chrome")
    }

    @Test func browserBetasAndOtherCallAppsOnBlackHoleShowAsListening() {
        let users = MicUsers.merge(
            readers: [.init(bundleID: "com.google.Chrome.canary.helper", inputs: [virtual]),
                      .init(bundleID: "com.tdesktop.Telegram", inputs: [virtual]),
                      .init(bundleID: "com.apple.WebKit.GPU", inputs: [virtual]),
                      .init(bundleID: "com.obsproject.obs-studio", inputs: [virtual])],
            running: ["com.google.Chrome.canary": "Google Chrome Canary", "com.tdesktop.Telegram": "Telegram",
                      "com.apple.SafariTechnologyPreview": "Safari Technology Preview", "com.obsproject.obs-studio": "OBS"],
            virtualMic: virtual, deviceName: { names[$0] }, ownBundleID: "com.example.ownapp")
        #expect(users.map(\.name) == ["Google Chrome Canary", "OBS", "Safari Technology Preview", "Telegram"])
        #expect(users.allSatisfy { $0.state == .virtualMic })
        #expect(users.filter(CallApps.hears).map(\.name) == ["Google Chrome Canary", "Safari Technology Preview", "Telegram"])
    }

    @Test func mergeSortsProblemsFirstAndListsIdleMeetingApps() {
        let users = MicUsers.merge(
            readers: [.init(bundleID: "us.zoom.xos", inputs: [virtual]),
                      .init(bundleID: "com.tencent.meeting", inputs: [builtIn]),
                      .init(bundleID: "com.google.Chrome.helper", inputs: [])],
            running: ["us.zoom.xos": "Zoom", "com.tencent.meeting": "腾讯会议", "com.microsoft.teams2": "Microsoft Teams",
                      "com.google.Chrome": "Google Chrome"],
            virtualMic: virtual, deviceName: { names[$0] }, ownBundleID: "com.example.ownapp")
        #expect(users.map(\.name) == ["腾讯会议", "Zoom", "Microsoft Teams"])
        #expect(users.map(\.state) == [.otherMic("MacBook Pro 麦克风"), .virtualMic, .idle])
    }

    @Test func anyVirtualInputCountsAndOwnAppIsHidden() {
        let users = MicUsers.merge(
            readers: [.init(bundleID: "com.google.Chrome.helper", inputs: [builtIn]),
                      .init(bundleID: "com.google.Chrome.helper", inputs: [virtual]),
                      .init(bundleID: "com.example.ownapp", inputs: [virtual])],
            running: ["com.google.Chrome": "Google Chrome", "com.example.ownapp": "Own App"],
            virtualMic: virtual, deviceName: { names[$0] }, ownBundleID: "com.example.ownapp")
        #expect(users == [MicUser(bundleID: "com.google.Chrome", name: "Google Chrome", state: .virtualMic)])
    }

    @Test func larkWeComAndWebexMeetingsAreCalls() {
        let calls = MicUsers.calls(
            readers: [.init(bundleID: "com.larksuite.larkApp.helper", inputs: [builtIn]),
                      .init(bundleID: "com.tencent.WeWorkMac", inputs: [builtIn]),
                      .init(bundleID: "com.webex.meetingmanager", inputs: [builtIn]),
                      .init(bundleID: "com.tencent.xinWeChat", inputs: [builtIn])],
            running: ["com.larksuite.larkApp": "Lark", "com.tencent.WeWorkMac": "企业微信",
                      "com.webex.meetingmanager": "Webex Meetings", "com.tencent.xinWeChat": "微信"])
        #expect(calls == ["com.larksuite.larkApp": "Lark", "com.tencent.WeWorkMac": "企业微信",
                          "com.webex.meetingmanager": "Webex Meetings"])
    }

    @Test func applesOwnMicReadersAreNotMeetings() {
        let users = MicUsers.merge(
            readers: [.init(bundleID: "com.apple.Sound-Settings.extension", inputs: [builtIn]),
                      .init(bundleID: "com.apple.FaceTime", inputs: [builtIn])],
            running: ["com.apple.Sound-Settings.extension": "Sound (System Settings)", "com.apple.FaceTime": "FaceTime"],
            virtualMic: virtual, deviceName: { names[$0] }, ownBundleID: "com.example.ownapp")
        #expect(users.map(\.name) == ["FaceTime"])
    }
}

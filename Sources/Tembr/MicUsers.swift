import AppKit
import CoreAudio
import Foundation

enum CallApps {
    static let browsers: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary", "org.chromium.Chromium",
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "company.thebrowser.Browser", "org.mozilla.firefox",
        "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly", "com.microsoft.edgemac", "com.microsoft.edgemac.Beta",
        "com.microsoft.edgemac.Dev", "com.microsoft.edgemac.Canary", "com.brave.Browser", "com.operasoftware.Opera",
        "com.operasoftware.OperaGX", "com.vivaldi.Vivaldi", "ru.yandex.desktop.yandex-browser", "com.kagi.kagimacOS",
        "com.duckduckgo.macos.browser",
    ]

    static let known: Set<String> = MicUsers.meetingApps.union(browsers).union([
        "com.apple.FaceTime", "com.tinyspeck.slackmacgap", "com.hnc.Discord", "com.hnc.DiscordPTB", "com.hnc.DiscordCanary",
        "ru.keepcoder.Telegram", "com.tdesktop.Telegram", "net.whatsapp.WhatsApp", "com.tencent.xinWeChat",
        "org.whispersystems.signal-desktop", "com.skype.skype", "com.viber.osx", "jp.naver.line.mac", "com.kakao.KakaoTalkMac",
        "im.riot.app",
    ])

    static let recorders = [
        "com.obsproject.obs-studio", "com.lihaoyun6.QuickRecorder", "org.audacityteam.audacity", "net.sourceforge.audacity",
        "com.rogueamoeba.", "com.timpler.screenstudio", "pl.maketheweb.cleanshotx", "com.loom.desktop", "com.ableton.live",
        "com.cockos.reaper", "com.adobe.Audition", "com.adobe.PremierePro", "com.blackmagic-design.DaVinciResolve",
        "com.techsmith.", "net.telestream.", "com.wulkano.kap", "com.ecamm.EcammLive", "com.descript.", "com.steinberg.",
        "com.avid.", "com.presonus.", "com.image-line.", "com.bitwig.", "com.izotope.", "com.streamlabs.slobs",
        "com.elgato.WaveLink", "com.ocenaudio", "com.goodsnooze.MacWhisper", "so.cap.desktop", "tv.tella.",
        "com.soniox.", "org.parakeetai.",
    ].map { $0.lowercased() }

    static func isRecorder(_ bundleID: String) -> Bool {
        let id = bundleID.lowercased()
        return recorders.contains { id.hasPrefix($0) }
    }

    static func hears(_ user: MicUser) -> Bool { user.state == .virtualMic && !isRecorder(user.bundleID) }

    static func rank(_ bundleID: String) -> Int {
        guard known.contains(bundleID) else { return 0 }
        return browsers.contains(bundleID) ? 1 : 2
    }

    static func unheard(_ users: [MicUser]) -> MicUser? {
        let heard = users.filter(hears).map { rank($0.bundleID) }.max() ?? 0
        return users.filter { $0.state.isOther && rank($0.bundleID) > heard }.max { rank($0.bundleID) < rank($1.bundleID) }
    }
}

struct MicUser: Identifiable, Equatable {
    enum State: Equatable {
        case virtualMic
        case otherMic(String)
        case idle
    }

    let bundleID: String
    let name: String
    let state: State
    var id: String { bundleID }
}

enum MicUsers {
    static let meetingApps: Set<String> = [
        "us.zoom.xos", "com.tencent.meeting", "com.microsoft.teams2", "com.microsoft.teams",
        "com.electron.lark", "com.bytedance.lark", "com.larksuite.larkApp", "com.alibaba.DingTalkMac",
        "com.tencent.WeWorkMac", "Cisco-Systems.Spark", "com.webex.meetingmanager",
    ]

    struct Reader: Equatable {
        var bundleID: String
        var inputs: [AudioObjectID]
    }

    static func owner(of bundleID: String, running: Set<String>) -> String? {
        if bundleID.hasPrefix("com.apple.WebKit") {
            return ["com.apple.Safari", "com.apple.SafariTechnologyPreview"].first(where: running.contains)
        }
        var parts = bundleID.split(separator: ".").map(String.init)
        while !parts.isEmpty {
            let id = parts.joined(separator: ".")
            if running.contains(id) { return id }
            parts.removeLast()
        }
        return nil
    }

    static let appleCallApps: Set<String> = ["com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.apple.FaceTime"]

    static func isSystemUI(_ app: String) -> Bool {
        app.hasPrefix("com.apple.") && !appleCallApps.contains(app)
    }

    static func merge(readers: [Reader], running: [String: String], virtualMic: AudioObjectID,
                      deviceName: (AudioObjectID) -> String?, ownBundleID: String) -> [MicUser] {
        let ids = Set(running.keys)
        var inputs: [String: Set<AudioObjectID>] = [:]
        for r in readers where !r.inputs.isEmpty {
            guard let app = owner(of: r.bundleID, running: ids), app != ownBundleID, !isSystemUI(app) else { continue }
            inputs[app, default: []].formUnion(r.inputs)
        }
        var users = inputs.map { app, devices -> MicUser in
            let state: MicUser.State = devices.contains(virtualMic)
                ? .virtualMic
                : .otherMic(devices.sorted().compactMap(deviceName).first ?? "")
            return MicUser(bundleID: app, name: running[app] ?? app, state: state)
        }
        for app in ids.intersection(meetingApps) where inputs[app] == nil {
            users.append(MicUser(bundleID: app, name: running[app] ?? app, state: .idle))
        }
        func rank(_ s: MicUser.State) -> Int {
            switch s { case .otherMic: 0; case .virtualMic: 1; case .idle: 2 }
        }
        return users.sorted { (rank($0.state), $0.name) < (rank($1.state), $1.name) }
    }

    @MainActor
    static func current(virtualMic: AudioObjectID) -> [MicUser] {
        var running: [String: String] = [:]
        for app in NSWorkspace.shared.runningApplications {
            guard let id = app.bundleIdentifier else { continue }
            running[id] = app.localizedName ?? id
        }
        return merge(readers: readers(), running: running, virtualMic: virtualMic,
                     deviceName: AudioDevices.name, ownBundleID: Bundle.main.bundleIdentifier ?? "")
    }

    static func calls(readers: [Reader], running: [String: String]) -> [String: String] {
        let ids = Set(running.keys)
        var out: [String: String] = [:]
        for r in readers where !r.inputs.isEmpty {
            if let app = owner(of: r.bundleID, running: ids), meetingApps.contains(app) { out[app] = running[app] ?? app }
        }
        return out
    }

    @MainActor
    static func currentCalls() -> [String: String] {
        var running: [String: String] = [:]
        for app in NSWorkspace.shared.runningApplications {
            guard let id = app.bundleIdentifier, meetingApps.contains(id) else { continue }
            running[id] = app.localizedName ?? id
        }
        return running.isEmpty ? [:] : calls(readers: readers(), running: running)
    }

    static func readers() -> [Reader] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        return objects(system, kAudioHardwarePropertyProcessObjectList).compactMap { process in
            var running: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            var addr = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningInput,
                                                  mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(process, &addr, 0, nil, &size, &running) == noErr, running != 0,
                  let bundleID = AudioDevices.string(process, kAudioProcessPropertyBundleID), !bundleID.isEmpty else { return nil }
            return Reader(bundleID: bundleID, inputs: objects(process, kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeInput))
        }
    }

    private static func objects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }
}

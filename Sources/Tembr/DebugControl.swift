import AppKit
import AVFoundation
import CryptoKit
import Foundation

struct DebugReply {
    var id: String
    var ok = true
    var error: (code: String, message: String)?
    var data: Any?
    var log: [String] = []

    static let maxLogLines = 200
    static let maxLogBytes = 48_000

    static func carriesText(dev: Bool = DevBuild.isDev, debug: Bool) -> Bool { dev && debug }

    static func logsText(dev: Bool = DevBuild.isDev, debug: Bool, diagnostics: Bool) -> Bool { dev ? debug : diagnostics }

    func json() -> String {
        var lines = Array(log.suffix(Self.maxLogLines))
        while lines.reduce(0, { $0 + $1.utf8.count }) > Self.maxLogBytes, !lines.isEmpty { lines.removeFirst() }
        var o: [String: Any] = ["id": id, "ok": ok, "log": lines]
        if let error { o["error"] = ["code": error.code, "message": error.message] }
        if let data, JSONSerialization.isValidJSONObject(["d": data]) { o["data"] = data }
        guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) else {
            return #"{"id":"\#(id)","ok":false,"error":{"code":"encode","message":"reply not JSON"}}"#
        }
        return String(decoding: d, as: UTF8.self)
    }
}

nonisolated(unsafe) var debugLogCapture: [String]?

@MainActor enum DebugRun {
    static var reply: DebugReply?
    static var key: SymmetricKey?
    static var ignored = 0

    static func ignore() {
        ignored += 1
        if ignored <= 3 || ignored % 100 == 0 { debugLog("debug control: ignored \(ignored) command(s) without this launch's token") }
    }
}

// MARK: - The token of this launch

enum DebugToken {
    static func file(in folder: URL = DevBuild.supportURL, channel: String? = DevBuild.channel) -> URL {
        folder.appendingPathComponent("debug-token" + DevBuild.fileSuffix(channel))
    }

    static func create(at url: URL) -> SymmetricKey? {
        let key = SymmetricKey(size: .bits256)
        let hex = key.withUnsafeBytes { Data($0) }.hexString
        return PrivateFiles.replace(url, with: Data(hex.utf8)) ? key : nil
    }

    static func read(_ url: URL) -> SymmetricKey? {
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              let data = Data(hex: text.trimmingCharacters(in: .whitespacesAndNewlines)), data.count == 32 else { return nil }
        return SymmetricKey(data: data)
    }
}

enum DebugAuth {
    static func signature(_ command: String, id: String?, key: SymmetricKey) -> String {
        Data(HMAC<SHA256>.authenticationCode(for: signed(command, id: id), using: key)).hexString
    }

    static func command(from note: Notification, key: SymmetricKey) -> (text: String, id: String?)? {
        let text = note.object as? String ?? ""
        let id = note.userInfo?["id"] as? String
        guard let auth = note.userInfo?["auth"] as? String, let code = Data(hex: auth),
              HMAC<SHA256>.isValidAuthenticationCode(code, authenticating: signed(text, id: id), using: key) else { return nil }
        return (text, id)
    }

    static func seal(_ reply: String, key: SymmetricKey) -> String? {
        (try? ChaChaPoly.seal(Data(reply.utf8), using: key))?.combined.base64EncodedString()
    }

    static func open(_ sealed: String, key: SymmetricKey) -> String? {
        guard let data = Data(base64Encoded: sealed), let box = try? ChaChaPoly.SealedBox(combined: data),
              let plain = try? ChaChaPoly.open(box, using: key) else { return nil }
        return String(decoding: plain, as: UTF8.self)
    }

    private static func signed(_ command: String, id: String?) -> Data { Data("command\n\(id ?? "")\n\(command)".utf8) }
}

extension Data {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }

    init?(hex: String) {
        guard hex.count % 2 == 0, hex.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hex.count / 2)
        var i = hex.startIndex
        while i < hex.endIndex {
            let next = hex.index(i, offsetBy: 2)
            guard let byte = UInt8(hex[i..<next], radix: 16) else { return nil }
            bytes.append(byte)
            i = next
        }
        self.init(bytes)
    }
}

@MainActor func debugFail(_ message: String, code: String = "failed") {
    debugLog(message)
    DebugRun.reply?.ok = false
    DebugRun.reply?.error = (code, message)
}

extension AppModel {
    func runDebugCommand(_ cmd: String, id: String?) {
        guard let id else { debugCommand(cmd); return }
        DebugRun.reply = DebugReply(id: id)
        debugLogCapture = []
        debugCommand(cmd)
        var reply = DebugRun.reply ?? DebugReply(id: id)
        reply.log = debugLogCapture ?? []
        debugLogCapture = nil
        DebugRun.reply = nil
        guard let key = DebugRun.key, let sealed = DebugAuth.seal(reply.json(), key: key) else { return }
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(DevBuild.debugChannel + ".reply"), object: sealed, userInfo: nil, deliverImmediately: true)
    }

    func debugSnapshot(_ only: [String]) -> [String: Any] {
        let content = DebugReply.carriesText(debug: settings.debug)
        var all: [String: () -> Any] = [:]
        all["build"] = { [
            "version": DevBuild.version, "dev": DevBuild.isDev, "label": DevBuild.label ?? "",
            "channel": DevBuild.channel ?? "", "pid": Int(ProcessInfo.processInfo.processIdentifier),
        ] }
        all["permissions"] = { [
            "systemAudio": self.systemAudioOK, "systemAudioRefused": self.systemAudioRefused, "speech": self.speechOK,
            "mic": String(describing: self.micStatus.rawValue), "talkNeedsPermission": self.talkNeedsPermission,
        ] }
        all["listen"] = { [
            "running": self.listen.isRunning, "status": self.status, "source": self.settings.listenSource,
            "sourceSelection": self.sourceSelection, "lang": self.listen.activeLang?.locale ?? "",
            "target": self.settings.target, "recognizer": Recognition.name, "recordTrack": Recognition.recordTrack,
            "identifyingLanguage": self.identifyingLanguage, "liveID": self.store.liveID ?? "",
            "autoEnded": self.autoEnded, "endPending": self.ending.map { "\($0.reason)" } ?? "",
            "cloud": [
                "service": self.cloud.service ?? "", "offered": self.cloud.offered, "listening": self.cloud.listening,
            ] as [String: Any],
            "modelProblem": self.modelProblem.map { "\($0)" } ?? "",
            "translation": [
                "googleDown": self.translationHealth.googleDown, "googleOff": self.translationHealth.googleOff,
                "sentencesUntranslated": self.translationHealth.sentencesUntranslated,
            ],
        ].merging(content ? ["liveSource": self.liveSource, "liveTranslation": self.liveTranslation] : [:]) { a, _ in a } }
        all["room"] = { [
            "running": self.roomListen.isRunning, "lang": self.roomListen.activeLang?.locale ?? "",
            "echo": String(describing: self.roomListen.echoGate.echo), "echoCancelled": self.roomListen.hearsEchoCancelled,
            "music": self.roomListen.echoGate.playingMusic(), "micSilent": self.roomMicSilent,
            "micLost": self.roomMicLost ?? "", "micDenied": self.hybridMicDenied, "held": self.heldRoom.count,
            "voicedSeconds": self.roomListen.router.stats().voicedTotal,
            "mic": (self.settings.hearsBoth ? self.roomListen : self.listen).roomMicUID ?? "",
            "micChosen": self.settings.roomMicUID,
            "mics": AudioDevices.roomMicChoices().map { "\($0.device.uid)=\($0.device.name)" },
        ] }
        all["display"] = { [
            "mode": self.settings.displayMode, "notesShown": self.notesShown,
            "notesWindow": [
                "visible": self.notesWindow.isVisible, "layout": "\(self.notesWindow.layout)",
                "frame": self.notesWindow.frame.map { [$0.origin.x, $0.origin.y, $0.width, $0.height] } ?? [],
            ] as [String: Any],
            "overlay": ["shown": self.overlay.isShown, "expanded": self.overlay.expanded],
            "keyWindow": NSApp.keyWindow?.title ?? "",
            "onboardingStep": self.onboardingStep, "mainShow": self.mainShow ?? "",
            "dock": ["shown": NSApp.activationPolicy() == .regular, "setting": self.settings.showInDock, "live": DockIcon.live],
        ] }
        all["notes"] = { [
            "state": "\(self.notes.state)", "topics": self.notes.notes.topics.count,
            "covered": self.notes.notes.covered, "glossary": self.notes.glossary.count, "fresh": self.notes.fresh.count,
        ] }
        all["speak"] = { [
            "enabled": self.settings.speakEnabled, "phase": "\(self.speakPhase)", "mic": self.speak.micDeviceName,
            "output": self.speak.outputDevice()?.name ?? "", "voiceMicInUse": self.voiceMic.inUse,
            "handsFree": self.speak.handsFree,
            "test": ["shown": self.speakTestShown, "phase": "\(self.speakTester.phase)"] as [String: Any],
        ] }
        all["ai"] = { [
            "keyState": "\(self.ling.keyState)", "hasKey": self.ling.hasKey,
            "provider": self.settings.aiConfig.provider.id.rawValue, "model": self.settings.aiConfig.textModel,
            "check": self.ling.aiCheck.summary,
        ] }
        all["import"] = { [
            "current": self.importer.current?.id ?? "", "phase": "\(self.importer.phase)",
            "queue": self.importer.queue.map(\.id),
        ] }
        all["records"] = { [
            "count": self.store.sessions.count, "latest": self.store.sessions.first?.id ?? "",
        ] }
        all["problem"] = { self.problem ?? "" }

        var out: [String: Any] = ["schema": 1, "at": ISO8601DateFormatter().string(from: Date())]
        let keys = only.isEmpty ? Array(all.keys) : only
        for k in keys {
            if let f = all[k] { out[k] = f() } else { debugFail("state: no section \(k) (have \(all.keys.sorted().joined(separator: ",")))", code: "bad_argument") }
        }
        return out
    }
}

// MARK: - A sound file instead of the Mac's sound

final class FileAudioSource: AudioSource {
    var onAudio: ((AVAudioPCMBuffer) -> Void)?
    private let url: URL
    private var timer: DispatchSourceTimer?

    init(_ url: URL) { self.url = url }

    func start() throws {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat, step = AVAudioFrameCount(format.sampleRate / 50)
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: Brand.label("file-audio")))
        timer.schedule(deadline: .now(), repeating: 0.02, leeway: .milliseconds(1))
        timer.setEventHandler { [onAudio] in
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: step) else { return }
            if file.framePosition < file.length { try? file.read(into: buffer, frameCount: step) }
            if buffer.frameLength == 0 {
                buffer.frameLength = step
                for b in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList) { memset(b.mData, 0, Int(b.mDataByteSize)) }
            }
            onAudio?(buffer)
        }
        timer.resume()
        self.timer = timer
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }
}

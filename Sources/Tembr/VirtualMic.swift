import AppKit
import AVFoundation
import CoreAudio
import CryptoKit
import Foundation
import Speech

/// the standard administrator prompt. (Downloaded, not bundled: we don't redistribute the GPL
@MainActor
final class VirtualMicInstaller: ObservableObject {
    enum State: Equatable {
        case idle
        case downloading
        case installing
        case reloading
        case testing
        case failed(String)
    }

    struct TestResult: Equatable {
        var heard: Bool
        var text: String
        var levels: [Float]
        var problem: String? = nil
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var test: TestResult?
    @Published private(set) var generation = 0

    static let packageURL = URL(string: "https://existential.audio/downloads/BlackHole2ch-0.7.1.pkg")!
    static let packageSHA256 = "57b540f27a3e29c37e310e01bee0fdfab76733087e47f997ef9dccf851400dcf"
    static let driverPath = "/Library/Audio/Plug-Ins/HAL/BlackHole2ch.driver"
    static let testPhrase = "Hi, can you hear me?"

    var speakThrough: ((_ text: String, _ language: String, _ device: OutputDevice) async -> Void)?
    var onLoaded: (() -> Void)?
    var session: URLSession = .shared

    var device: OutputDevice? { AudioDevices.virtualMic }
    var isLoaded: Bool { device != nil }
    var isOnDisk: Bool { FileManager.default.fileExists(atPath: Self.driverPath) }
    var busy: Bool { [.downloading, .installing, .reloading, .testing].contains(state) }
    var passed: Bool { test?.heard == true }

    var isInstalled: Bool { isLoaded }

    func next() {
        if !isOnDisk && !isLoaded { install() } else if !isLoaded { reload() } else { runTest() }
    }

    func install(verifyOnly: Bool = false, onInstalled: (() -> Void)? = nil) {
        guard !busy else { return }
        Task {
            guard let pkg = await download() else { return }
            if verifyOnly {
                Self.discard(pkg)
                state = .idle
                return
            }
            state = .installing
            try? await Task.sleep(nanoseconds: 200_000_000)
            let installed = runPrivileged(Self.installCommand(package: pkg.path, sha256: Self.packageSHA256), prompt: Self.installPrompt)
            Self.discard(pkg)
            guard installed else { return }
            state = .reloading
            await waitForDevice(onLoaded: onInstalled)
        }
    }

    func reload() {
        guard !busy else { return }
        Task {
            state = .reloading
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard runPrivileged(Self.restartAudio, prompt: L("\(appDisplayName)要让系统认出虚拟麦克风，声音会断约 1 秒。")) else { return }
            await waitForDevice(onLoaded: nil)
        }
    }

    func runTest() {
        guard !busy, let device else { return }
        Task {
            state = .testing
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
            }
            guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
                test = .init(heard: false, text: "", levels: [], problem: L("试音要用麦克风权限，请在系统设置里允许\(appDisplayName)"))
                state = .idle
                return
            }
            test = await LoopbackTest.run(device: device, phrase: Self.testPhrase) { [weak self] in
                await self?.speakThrough?(Self.testPhrase, "en", device)
            }
            debugLog("virtual mic test: mic=\(AVCaptureDevice.authorizationStatus(for: .audio).rawValue) heard=\(test?.heard ?? false) text=\(test?.text ?? "")")
            state = .idle
        }
    }

    // MARK: Steps

    nonisolated static let restartAudio =
        "/bin/launchctl kickstart -k system/com.apple.audio.coreaudiod || /usr/bin/killall coreaudiod"

    nonisolated static let checkFailed = 65

    static var installPrompt: String {
        "\(appDisplayName) wants to install BlackHole 2ch, the free virtual microphone from Existential Audio, so people in the call can hear your translation."
    }

    nonisolated static let hasher = "/sbin/sha256"

    nonisolated static func installCommand(package: String, sha256: String, under base: String = "/private/var/tmp",
                                           installer: String = "/usr/sbin/installer", then restart: String = restartAudio,
                                           hasher: String = hasher) -> String {
        let steps = [
            "d=$(/usr/bin/mktemp -d \(shellQuote(base + "/" + Brand.slug + "-mic.XXXXXX"))) || exit 1",
            "p=\"$d/BlackHole2ch.pkg\"",
            "h=",
            "if /bin/cp \(shellQuote(package)) \"$p\"; then h=$(\(shellQuote(hasher)) -q \"$p\" 2>/dev/null || /usr/bin/shasum -a 256 \"$p\" | /usr/bin/cut -d ' ' -f 1); fi",
            "if [ \"$h\" = \(shellQuote(sha256)) ]; then \(shellQuote(installer)) -pkg \"$p\" -target /; rc=$?; else rc=\(checkFailed); fi",
            "/bin/rm -rf \"$d\"",
            "[ \"$rc\" -eq 0 ] || exit \"$rc\"",
            restart,
        ]
        return "/usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/sh -c " + shellQuote(steps.joined(separator: "; "))
    }

    nonisolated static func appleScript(_ command: String, prompt: String?) -> String {
        let run = "do shell script \(appleQuote(command))"
        guard let prompt else { return run }
        return run + " with prompt \(appleQuote(prompt)) with administrator privileges"
    }

    private static func discard(_ pkg: URL) {
        try? FileManager.default.removeItem(at: pkg.deletingLastPathComponent())
    }

    private func download() async -> URL? {
        state = .downloading
        do {
            let (tmp, response) = try await session.download(from: Self.packageURL)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                state = .failed(L("下载失败，请检查网络"))
                return nil
            }
            let digest = SHA256.hash(data: try Data(contentsOf: tmp)).map { String(format: "%02x", $0) }.joined()
            guard digest == Self.packageSHA256 else {
                try? FileManager.default.removeItem(at: tmp)
                debugLog("virtual mic: checksum mismatch \(digest)")
                state = .failed(L("安装包校验未通过，已中止安装"))
                return nil
            }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(Brand.slug + "-mic", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let pkg = dir.appendingPathComponent("BlackHole2ch.pkg")
            try? FileManager.default.removeItem(at: pkg)
            try FileManager.default.moveItem(at: tmp, to: pkg)
            debugLog("virtual mic: downloaded and verified \(pkg.path)")
            return pkg
        } catch {
            debugLog("virtual mic: download error \(error)")
            state = .failed(L("下载失败，请检查网络"))
            return nil
        }
    }

    private func runPrivileged(_ command: String, prompt: String) -> Bool {
        var errorInfo: NSDictionary?
        NSAppleScript(source: Self.appleScript(command, prompt: prompt))?.executeAndReturnError(&errorInfo)
        guard let errorInfo else { return true }
        let code = errorInfo[NSAppleScript.errorNumber] as? Int ?? 0
        debugLog("virtual mic: privileged command error \(errorInfo)")
        switch code {
        case -128: state = .idle
        case Self.checkFailed: state = .failed(L("安装包校验未通过，已中止安装"))
        default: state = .failed(L("安装未完成，请再试一次"))
        }
        return false
    }

    private func waitForDevice(onLoaded extra: (() -> Void)?) async {
        for _ in 0..<30 where !isLoaded {
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        generation += 1
        guard isLoaded else {
            state = .failed(isOnDisk ? L("系统还没认出它，点“让系统认出它”再试一次") : L("安装未完成，请再试一次"))
            return
        }
        debugLog("virtual mic: loaded")
        state = .idle
        onLoaded?()
        extra?()
        try? await Task.sleep(nanoseconds: 800_000_000)
        runTest()
    }

    nonisolated private static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    nonisolated private static func appleQuote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

// MARK: - Loopback test

enum LoopbackTest {
    @MainActor
    static func run(device: OutputDevice, phrase: String, play: @escaping () async -> Void) async -> VirtualMicInstaller.TestResult {
        let recorder = LoopbackRecorder()
        guard recorder.start(deviceID: device.id) else {
            return .init(heard: false, text: "", levels: [], problem: L("打不开虚拟麦克风，点“让系统认出它”后再试"))
        }
        try? await Task.sleep(nanoseconds: 150_000_000)
        await play()
        try? await Task.sleep(nanoseconds: 400_000_000)
        let buffers = recorder.stop()
        debugLog("loopback: \(buffers.first?.frameLength ?? 0) frames")
        let levels = LoopbackRecorder.levels(buffers, bars: 12)
        let loud = (levels.max() ?? 0) > 0.02
        let text = loud ? await transcribe(buffers, locale: "en-US") : ""
        return .init(heard: loud, text: text, levels: levels,
                     problem: loud ? nil : buffers.isEmpty ? L("虚拟麦克风未收到声音，请再试一次") : nil)
    }

    static func transcribe(_ buffers: [AVAudioPCMBuffer], locale: String) async -> String {
        await Recognition.transcribe(buffers, locale: locale)?.text ?? ""
    }
}

final class LoopbackRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    private var device = AudioObjectID(0)
    private var proc: AudioDeviceIOProcID?
    private(set) var sampleRate: Double = 48_000
    private var firstAt: Date?
    private var skip = 0
    var startedAt: Date? { lock.lock(); defer { lock.unlock() }; return firstAt }
    private let queue = DispatchQueue(label: Brand.label("loopback"))

    func start(deviceID: AudioObjectID) -> Bool {
        device = deviceID
        var rate = Float64(0)
        var size = UInt32(MemoryLayout<Float64>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        if AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &rate) == noErr, rate > 0 { sampleRate = rate }
        let status = AudioDeviceCreateIOProcIDWithBlock(&proc, deviceID, queue) { [weak self] _, input, _, _, _ in
            guard let self else { return }
            let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            guard let first = list.first, let data = first.mData else { return }
            let channels = max(1, Int(first.mNumberChannels))
            let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size / channels
            let p = data.assumingMemoryBound(to: Float.self)
            self.lock.lock()
            let from = min(self.skip, frames)
            self.skip -= from
            if from < frames {
                if self.firstAt == nil { self.firstAt = Date().addingTimeInterval(-Double(frames - from) / self.sampleRate) }
                for i in from..<frames { self.samples.append(p[i * channels]) }
            }
            self.lock.unlock()
        }
        guard status == noErr, let proc else {
            debugLog("loopback: io proc failed \(status)")
            return false
        }
        let started = AudioDeviceStart(deviceID, proc)
        debugLog("loopback: recording device \(deviceID) at \(sampleRate) Hz, start=\(started)")
        return started == noErr
    }

    func restart(skipping seconds: Double) {
        lock.lock()
        samples.removeAll(keepingCapacity: true)
        firstAt = nil
        skip = Int(seconds * sampleRate)
        lock.unlock()
    }

    func stop() -> [AVAudioPCMBuffer] {
        if let proc {
            AudioDeviceStop(device, proc)
            AudioDeviceDestroyIOProcID(device, proc)
        }
        proc = nil
        lock.lock(); let all = samples; lock.unlock()
        guard !all.isEmpty,
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(all.count)) else { return [] }
        buf.frameLength = AVAudioFrameCount(all.count)
        all.withUnsafeBufferPointer { buf.floatChannelData![0].update(from: $0.baseAddress!, count: all.count) }
        return [buf]
    }

    static func levels(_ buffers: [AVAudioPCMBuffer], bars: Int) -> [Float] {
        var samples: [Float] = []
        for b in buffers {
            guard let ch = b.floatChannelData?[0] else { continue }
            samples.append(contentsOf: UnsafeBufferPointer(start: ch, count: Int(b.frameLength)))
        }
        guard !samples.isEmpty else { return [] }
        let slice = max(1, samples.count / bars)
        return stride(from: 0, to: samples.count, by: slice).prefix(bars).map { start in
            let end = min(samples.count, start + slice)
            return min(1, samples[start..<end].reduce(0) { max($0, abs($1)) })
        }
    }
}

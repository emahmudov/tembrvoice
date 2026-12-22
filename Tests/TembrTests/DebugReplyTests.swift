import Foundation
import Testing
@testable import Tembr

@Suite struct DebugReplyTests {
    private func decode(_ r: DebugReply) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(r.json().utf8))) as? [String: Any] ?? [:]
    }

    @Test func successCarriesDataAndLog() {
        var r = DebugReply(id: "a1")
        r.data = ["listen": ["running": true]]
        r.log = ["debug command: state"]
        let o = decode(r)
        #expect(o["id"] as? String == "a1")
        #expect(o["ok"] as? Bool == true)
        #expect(o["error"] == nil)
        #expect(((o["data"] as? [String: Any])?["listen"] as? [String: Any])?["running"] as? Bool == true)
        #expect(o["log"] as? [String] == ["debug command: state"])
    }

    @Test func failureHasACode() {
        var r = DebugReply(id: "b2")
        r.ok = false
        r.error = ("unknown_command", "unknown debug command: x")
        let o = decode(r)
        #expect(o["ok"] as? Bool == false)
        #expect((o["error"] as? [String: Any])?["code"] as? String == "unknown_command")
    }

    @Test func dataThatIsNotJSONIsDroppedNotFatal() {
        var r = DebugReply(id: "c3")
        r.data = ["when": Date()]
        let o = decode(r)
        #expect(o["id"] as? String == "c3")
        #expect(o["data"] == nil)
    }

    @Test func longLogKeepsTheNewestLinesWithinTheLimit() {
        var r = DebugReply(id: "d4")
        r.log = (0..<1000).map { "line \($0) " + String(repeating: "x", count: 200) }
        let log = decode(r)["log"] as? [String] ?? []
        #expect(log.count <= DebugReply.maxLogLines)
        #expect(log.reduce(0) { $0 + $1.utf8.count } <= DebugReply.maxLogBytes)
        #expect(log.last?.hasPrefix("line 999 ") == true)
    }

    private static let readOnly: Set<String> = [
        "ping", "state", "micUsers", "shortcuts", "diagReport", "aiState", "dictationState", "endState", "fixState",
        "forwardState", "hybridState", "importState", "notesState", "overlayState", "recordState", "speakTestState", "vocabState",
    ]

    private func commandNames() throws -> Set<String> {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/Tembr")
        let files = try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        let label = "        case \""
        var names: Set<String> = []
        for file in files {
            var inside = false
            for line in try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n") {
                if line.hasPrefix("    func debugCommand(") || line.hasPrefix("    func dictationDebug(") { inside = true }
                if line == "    }" { inside = false }
                guard inside, line.hasPrefix(label), let end = line.range(of: "\":") else { continue }
                for part in line[line.index(line.startIndex, offsetBy: label.count - 1)..<end.lowerBound].split(separator: ",") {
                    let name = part.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
                    if !name.isEmpty, name.allSatisfy({ $0.isLetter }) { names.insert(name) }
                }
            }
        }
        return names
    }

    @MainActor @Test func releaseBuildsAnswerOnlyCommandsThatReadState() throws {
        let names = try commandNames()
        #expect(names.count > 150)
        #expect(names.contains { $0.hasPrefix("dictat") })
        #expect(["speakFile", "handsFree", "speakOn", "start", "mic", "roomMic", "voiceCloneFile", "talkDown", "forwardRecord"].allSatisfy(names.contains))
        #expect(AppModel.releaseDebugCommands == Self.readOnly)
        #expect(Self.readOnly.isSubset(of: names))
        for name in names.sorted() {
            let readOnly = Self.readOnly.contains(name)
            #expect((AppModel.refusal(name, dev: false) == nil) == readOnly, "\(name)")
            #expect((AppModel.refusal(name + ":on", dev: false) == nil) == readOnly, "\(name)")
            #expect(AppModel.refusal(name + ":on", dev: true) == nil, "\(name)")
        }
        for command in ["", "dictateFile:/tmp/x.wav", "dictationFuture", "unknownCommand", "State", "Ping"] {
            #expect(AppModel.refusal(command, dev: false) != nil, "\(command)")
        }
    }

    @MainActor @Test func releaseRepliesCarryNoCallText() {
        #expect(!DebugReply.carriesText(dev: false, debug: true))
        #expect(!DebugReply.carriesText(dev: true, debug: false))
        #expect(DebugReply.carriesText(dev: true, debug: true))
        let line = "LIVE [az→en] Salam => Hello"
        debugLogCapture = []
        contentLog(line, dev: false, debug: true, diagnostics: true)
        contentLog(line, dev: true, debug: false, diagnostics: true)
        #expect(debugLogCapture == [])
        contentLog(line, dev: true, debug: true, diagnostics: false)
        #expect(debugLogCapture == [line])
        debugLogCapture = nil
    }

    @Test func releaseLogsKeepCallTextOutUnlessDiagnosticsAreOn() {
        #expect(!DebugReply.logsText(dev: false, debug: true, diagnostics: false))
        #expect(DebugReply.logsText(dev: false, debug: false, diagnostics: true))
        #expect(DebugReply.logsText(dev: true, debug: true, diagnostics: false))
        #expect(!DebugReply.logsText(dev: true, debug: false, diagnostics: true))
    }

    @Test func launchArgumentsKeepOnlySystemSettings() {
        let kept = LaunchArguments.systemOnly([
            "debug": true, "diagnostics": true, "aiProvider": "custom", "aiCustomBase": "https://example.com/",
            "AppleLanguages": ["en"], "NSDocumentRevisionsDebugMode": true, "com.apple.CoreData.SQLDebug": 1,
        ])
        #expect(Set(kept.keys) == ["AppleLanguages", "NSDocumentRevisionsDebugMode", "com.apple.CoreData.SQLDebug"])
    }
}

@Suite struct PrivateLogTests {
    private func mode(_ path: String) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    @Test func devLogsLiveInTheUsersLibrary() {
        let library = NSHomeDirectory() + "/Library/Logs/Tembr"
        #expect(DevBuild.logFolder(override: nil, bundled: true).path.hasPrefix(library))
        #expect(DevBuild.logFolder(override: "/private/tmp/elsewhere", bundled: true).path.hasPrefix(library))
        #expect(DevBuild.logFolder(override: nil, bundled: false).path.hasPrefix(library))
        #expect(DevBuild.logFolder(override: "relative/folder", bundled: false).path.hasPrefix(library))
        #expect(!DevBuild.logPath.hasPrefix("/tmp"))
        #expect(mode(URL(fileURLWithPath: DevBuild.logPath).deletingLastPathComponent().path) == 0o700)
    }

    @Test func testRunsLogIntoTheirOwnFolder() {
        #expect(DevBuild.logFolder(override: "/private/tmp/test-logs", bundled: false).path == "/private/tmp/test-logs")
        guard let folder = Brand.env("LOG_DIR") else { return }
        #expect(DevBuild.logPath.hasPrefix(folder + "/"))
        #expect(!DevBuild.logPath.hasPrefix(NSHomeDirectory() + "/Library/Logs"))
    }

    @Test func logFilesAreForThisUserOnlyAndRotate() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tembr-log-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = PrivateFiles.rotate(dir.appendingPathComponent("Logs/Tembr Dev/Tembr-sec.log"), limit: 10)
        #expect(mode(log.deletingLastPathComponent().path) == 0o700)
        PrivateFiles.append("first line\n", to: log.path)
        PrivateFiles.append("second line\n", to: log.path)
        #expect(mode(log.path) == 0o600)
        #expect(try String(contentsOf: log, encoding: .utf8) == "first line\nsecond line\n")
        _ = PrivateFiles.rotate(log, limit: 10)
        let old = log.deletingLastPathComponent().appendingPathComponent("Tembr-sec.old.log")
        #expect(try String(contentsOf: old, encoding: .utf8) == "first line\nsecond line\n")
        #expect(!FileManager.default.fileExists(atPath: log.path))
        #expect(mode(old.path) == 0o600)
    }

    @Test func aLogThatIsALinkIsNotWrittenThrough() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tembr-log-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent("someone-else.txt")
        try "kept".write(to: target, atomically: true, encoding: .utf8)
        let link = dir.appendingPathComponent("Tembr.log")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        PrivateFiles.append("call text\n", to: link.path)
        #expect(try String(contentsOf: target, encoding: .utf8) == "kept")
    }
}

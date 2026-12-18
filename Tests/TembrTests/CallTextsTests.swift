import Foundation
import Testing
@testable import Tembr

@MainActor
private final class ExportPrefs: FolderExportPrefs {
    var exportOn = true
    var exportFolder = ""
}

@Suite struct CallTextsTests {
    private func temp(_ name: String) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tembr-calltexts-\(name)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func aMarkedCallIsKnownAsOneToRemove() {
        let folder = temp("marker")
        #expect(!CallText.marked(folder))
        CallText.mark(folder)
        #expect(CallText.marked(folder))
        try? FileManager.default.removeItem(at: folder)
    }

    @Test func recentFoldersKeepTheLatestFirstAndStayShort() throws {
        let defaults = try #require(UserDefaults(suiteName: "tembr-tests-\(UUID().uuidString)"))
        for i in 1...10 { TranscriptFolders.remember("/tmp/project-\(i)", defaults) }
        TranscriptFolders.remember("/tmp/project-5", defaults)
        let list = TranscriptFolders.recent(defaults)
        #expect(list.first == "/tmp/project-5")
        #expect(list.count == TranscriptFolders.limit)
        #expect(Set(list).count == list.count)
        TranscriptFolders.forget("/tmp/project-5", defaults)
        #expect(!TranscriptFolders.recent(defaults).contains("/tmp/project-5"))
    }

    @MainActor @Test func aFinishedCallIsWrittenToTheChosenFolderAndReported() async throws {
        let root = temp("sessions"), out = temp("project")
        let store = SessionStore(root: root)
        let prefs = ExportPrefs()
        prefs.exportFolder = out.path
        let exporter = FolderExporter(store: store, settings: prefs, indexURL: root.appendingPathComponent("index.json"))
        var reported: [String] = []
        exporter.onWritten = { reported.append($0) }

        let session = store.begin()
        store.append(TranscriptLine(id: "1", t: 1, speaker: "them", src: "Can we move the release to Friday?",
                                    dst: "Relizi cüməyə keçirə bilərikmi?", srcLang: "en", dstLang: "az"))
        store.end()
        exporter.ended(session.id)

        for _ in 0..<60 where reported.isEmpty { try await Task.sleep(nanoseconds: 100_000_000) }
        #expect(reported == [session.id])
        let files = try FileManager.default.contentsOfDirectory(atPath: out.path).filter { $0.hasSuffix(".md") }
        #expect(files.count == 1)
        let text = try String(contentsOf: out.appendingPathComponent(files[0]), encoding: .utf8)
        #expect(text.contains("Can we move the release to Friday?"))
        #expect(text.contains("Relizi cüməyə keçirə bilərikmi?"))
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: out)
    }
}

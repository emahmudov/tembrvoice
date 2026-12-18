import AppKit
import SwiftUI

// MARK: - What happens to a call's text

enum CallText {
    static let marker = "discard-after-call"

    static func mark(_ folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: folder.appendingPathComponent(marker).path, contents: nil)
    }

    static func marked(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(marker).path)
    }
}

enum TranscriptFolders {
    static let key = "transcriptFolders"
    static let limit = 8

    static func recent(_ defaults: UserDefaults = .standard) -> [String] { defaults.stringArray(forKey: key) ?? [] }

    static func remember(_ path: String, _ defaults: UserDefaults = .standard) {
        var list = recent(defaults).filter { $0 != path }
        list.insert(path, at: 0)
        defaults.set(Array(list.prefix(limit)), forKey: key)
    }

    static func forget(_ path: String, _ defaults: UserDefaults = .standard) {
        defaults.set(recent(defaults).filter { $0 != path }, forKey: key)
    }
}

extension AppModel {
    func callStarted(_ id: String) {
        if !settings.recordAudio { CallText.mark(store.folder(id)) }
    }

    func discardIfDone(_ id: String) {
        guard id != store.liveID, store.session(id) != nil, CallText.marked(store.folder(id)) else { return }
        if folderExport.on, folderExport.index.files[id] == nil { return }
        store.delete(id)
        folderExport.deleted(id)
        debugLog("call text: removed \(id) from this Mac")
    }

    func tidyCallTexts() {
        for s in store.sessions where s.id != store.liveID && CallText.marked(store.folder(s.id)) {
            if folderExport.on, folderExport.index.files[s.id] == nil {
                folderExport.ended(s.id)
            } else {
                discardIfDone(s.id)
            }
        }
    }

    var transcriptFolder: URL? { folderExport.on ? folderExport.folder : nil }

    func saveTranscripts(to url: URL?) {
        if let url {
            TranscriptFolders.remember(url.path)
            folderExport.choose(url)
        } else {
            folderExport.turnOff()
        }
        objectWillChange.send()
    }

    func chooseTranscriptFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Save Here"
        panel.message = "Choose or create a folder for this project's call transcripts."
        NSApp.activate()
        if panel.runModal() == .OK, let url = panel.url { saveTranscripts(to: url) }
    }
}

// MARK: - Folder menu

struct TranscriptFolderMenu: View {
    @ObservedObject var model: AppModel
    @ObservedObject var exporter: FolderExporter
    var compact = false

    private var current: URL? { exporter.on ? exporter.folder : nil }

    var body: some View {
        Group {
            if compact {
                menu.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            } else {
                menu.menuStyle(.button)
            }
        }
        .fixedSize()
        .accessibilityLabel(current.map { "Transcripts are saved to \($0.lastPathComponent)" } ?? "Transcripts are not saved")
    }

    private var menu: some View {
        Menu {
            Button {
                model.saveTranscripts(to: nil)
            } label: {
                if current == nil { Label("Don't save", systemImage: "checkmark") } else { Text("Don't save") }
            }
            let recent = TranscriptFolders.recent()
            if !recent.isEmpty {
                Divider()
                ForEach(recent, id: \.self) { path in
                    let url = URL(fileURLWithPath: path)
                    Button {
                        model.saveTranscripts(to: url)
                    } label: {
                        if current?.path == path { Label(url.lastPathComponent, systemImage: "checkmark") } else { Text(url.lastPathComponent) }
                    }
                }
            }
            Divider()
            Button("Choose Folder…") { model.chooseTranscriptFolder() }
            if let current {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([current]) }
            }
        } label: {
            if compact {
                HStack(spacing: 4) {
                    Image(systemName: current == nil ? "tray" : "folder")
                    Text(current.map { "Saving to \($0.lastPathComponent)" } ?? "Not saved")
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            } else {
                Text(current?.lastPathComponent ?? "Don't save")
            }
        }
    }
}

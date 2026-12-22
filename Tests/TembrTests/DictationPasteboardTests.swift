import AppKit
import Carbon
import Foundation
import Testing
@testable import Tembr

// MARK: - A real pasteboard of its own (never the user's clipboard)

@MainActor
@Suite struct DictationPasteboardTests {
    private func board() -> (NSPasteboard, SystemPasteboard) {
        let pb = NSPasteboard(name: NSPasteboard.Name("tembr-test-\(UUID().uuidString)"))
        let name = "dictation-board-\(UUID().uuidString)"
        let store = UserDefaults(suiteName: name)!
        store.removePersistentDomain(forName: name)
        return (pb, SystemPasteboard(pb, defaults: store))
    }

    @Test func everyItemAndTypeComesBack() async throws {
        let (pb, board) = board()
        defer { pb.releaseGlobally() }
        #expect(board.reading == .allowed)
        pb.clearContents()
        let a = NSPasteboardItem()
        a.setString("first", forType: .string)
        a.setData(Data([1, 2, 3]), forType: NSPasteboard.PasteboardType("com.example.raw"))
        let b = NSPasteboardItem()
        b.setString("second", forType: .string)
        pb.writeObjects([a, b])
        let saved = try #require(board.save())
        #expect(saved.count == 2)

        var reads = 0
        let mine = board.offer("dictated text") { reads += 1 }
        #expect(pb.changeCount == mine)
        #expect(pb.types?.contains(SystemPasteboard.transient) == true)
        #expect(pb.types?.contains(SystemPasteboard.concealed) == true)
        #expect(reads == 0)
        #expect(pb.string(forType: .string) == "dictated text")
        try await Task.sleep(for: .milliseconds(50))
        #expect(reads == 1)
        #expect(pb.string(forType: .string) == "dictated text")
        try await Task.sleep(for: .milliseconds(50))
        #expect(reads == 1)

        board.restore(saved)
        let items = try #require(pb.pasteboardItems)
        #expect(items.count == 2)
        #expect(items[0].string(forType: .string) == "first")
        #expect(items[0].data(forType: NSPasteboard.PasteboardType("com.example.raw")) == Data([1, 2, 3]))
        #expect(items[1].string(forType: .string) == "second")
        #expect(pb.types?.contains(SystemPasteboard.transient) != true)
    }

    @Test func anEmptyClipboardStaysEmpty() throws {
        let (pb, board) = board()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        let saved = try #require(board.save())
        #expect(saved.isEmpty)
        _ = board.offer("dictated") {}
        board.restore(saved)
        #expect(pb.pasteboardItems?.isEmpty ?? true)
    }

    @Test func aCopyLeftForTheUserIsPlainText() {
        let (pb, board) = board()
        defer { pb.releaseGlobally() }
        let count = board.put("Copied for you.")
        #expect(pb.changeCount == count)
        #expect(pb.string(forType: .string) == "Copied for you.")
        #expect(pb.types?.contains(SystemPasteboard.transient) != true)
    }

    @Test func commandVIsLookedUpTheWayMacOSReadsShortcuts() throws {
        func layout(_ id: String) -> TISInputSource? {
            let filter = [kTISPropertyInputSourceID as String: id] as CFDictionary
            return (TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource])?.first
        }
        let us = try #require(layout("com.apple.keylayout.US"))
        let dvorak = try #require(layout("com.apple.keylayout.Dvorak"))
        let dvorakQwertyCommand = try #require(layout("com.apple.keylayout.DVORAK-QWERTYCMD"))
        #expect(KeyLayout.commandCode(for: "v", in: us) == kVK_ANSI_V)
        #expect(KeyLayout.commandCode(for: "v", in: dvorak) == kVK_ANSI_Period)
        #expect(KeyLayout.commandCode(for: "v", in: dvorakQwertyCommand) == kVK_ANSI_V)
    }
}

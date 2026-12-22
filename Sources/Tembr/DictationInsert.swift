import AppKit
import ApplicationServices
import Carbon.HIToolbox

// MARK: - Where the cursor is

struct FocusSnapshot: Equatable {
    var app: String?
    var ownApp = false
    var role: String?
    var subrole: String?
    var canSetSelectedText = false
    var length: Int?
    var selection: NSRange?
    var before: String?
    var inWeb = false
    var secureInput = false
    var ownField: OwnField = .none

    enum OwnField: Equatable { case none, text, secure }

    var isSecure: Bool {
        secureInput || subrole == InsertPlanner.secureRole || role == InsertPlanner.secureRole || ownField == .secure
    }
}

enum InsertPlan: Equatable {
    case accessibility
    case paste
    case keepReady(KeepReason)
    case refuse

    enum KeepReason: Equatable { case noPermission, nothingFocused, notText }
}

enum InsertPlanner {
    static let secureRole = "AXSecureTextField"
    static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
    static let notTextRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXMenu", "AXMenuBar", "AXMenuItem",
        "AXMenuBarItem", "AXImage", "AXStaticText", "AXList", "AXOutline", "AXTable", "AXRow", "AXCell", "AXColumn",
        "AXSlider", "AXToolbar", "AXTabGroup", "AXSplitter", "AXDockItem", "AXDisclosureTriangle", "AXIncrementor",
        "AXBrowser", "AXColorWell", "AXLink", "AXProgressIndicator", "AXScrollBar", "AXValueIndicator",
    ]
    static let finder = "com.apple.finder"

    static func plan(_ focus: FocusSnapshot?, trusted: Bool) -> InsertPlan {
        guard trusted else { return .keepReady(.noPermission) }
        guard let focus, focus.app != nil || focus.ownApp else { return .keepReady(.nothingFocused) }
        if focus.isSecure { return .refuse }
        if focus.ownApp { return focus.ownField == .text ? .paste : .keepReady(.notText) }
        guard let role = focus.role else { return .paste }
        let text = textRoles.contains(role) || focus.subrole == "AXSearchField"
        if !text && notTextRoles.contains(role) { return .keepReady(.notText) }
        if !text && focus.app == finder { return .keepReady(.notText) }
        if text && !focus.inWeb && focus.canSetSelectedText && focus.length != nil { return .accessibility }
        return .paste
    }

    static func inserted(before: FocusSnapshot, length: Int?, selection: NSRange?) -> Bool {
        guard let old = before.length, let new = length else { return false }
        if new != old { return true }
        guard let was = before.selection, let now = selection else { return false }
        return was != now
    }
}

// MARK: - The parts of macOS the inserter touches

@MainActor
protocol FocusSource: AnyObject {
    var trusted: Bool { get }
    func snapshot() -> FocusSnapshot?
    func setSelectedText(_ text: String) -> Bool
    func measure() -> (length: Int?, selection: NSRange?)
}

@MainActor
protocol PasteTarget: AnyObject {
    var changeCount: Int { get }
    func save() -> [[String: Data]]
    func put(_ text: String, transient: Bool) -> Int
    func restore(_ items: [[String: Data]])
    func pressPaste() -> Bool
}

// MARK: - Putting the text in

@MainActor
final class TextInserter {
    enum Outcome: Equatable {
        case typed, pasted, copied(InsertPlan.KeepReason), refused, failed
    }

    static let restoreAfter = 0.45
    static let checkAfter = 0.06

    let focus: FocusSource
    let board: PasteTarget
    var later: (Double, @escaping @MainActor () -> Void) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { work() } }
    }

    init(focus: FocusSource, board: PasteTarget) {
        self.focus = focus
        self.board = board
    }

    func insert(_ raw: String, done: @escaping @MainActor (Outcome) -> Void) {
        let snapshot = focus.trusted ? focus.snapshot() : nil
        let plan = InsertPlanner.plan(snapshot, trusted: focus.trusted)
        let text = DictationSpacing.adjust(raw, after: snapshot?.before)
        debugLog("dictation: insert plan \(plan) role=\(snapshot?.role ?? "-") app=\(snapshot?.app ?? "-") \(text.count) chars")
        switch plan {
        case .refuse:
            done(.refused)
        case .keepReady(let reason):
            _ = board.put(raw, transient: false)
            done(.copied(reason))
        case .paste:
            done(paste(text))
        case .accessibility:
            guard let snapshot, focus.setSelectedText(text) else { done(paste(text)); return }
            later(Self.checkAfter) { [self] in
                let now = focus.measure()
                if InsertPlanner.inserted(before: snapshot, length: now.length, selection: now.selection) {
                    done(.typed)
                } else {
                    debugLog("dictation: the app ignored the text, pasting instead")
                    done(paste(text))
                }
            }
        }
    }

    private func paste(_ text: String) -> Outcome {
        let saved = board.save()
        let mine = board.put(text, transient: true)
        guard board.pressPaste() else {
            board.restore(saved)
            _ = board.put(text, transient: false)
            return .copied(.noPermission)
        }
        later(Self.restoreAfter) { [board] in
            if board.changeCount == mine { board.restore(saved) }
        }
        return .pasted
    }
}

// MARK: - Accessibility

@MainActor
final class SystemFocus: FocusSource {
    private var element: AXUIElement?

    var trusted: Bool { AXIsProcessTrusted() }

    static func ask() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    static func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func snapshot() -> FocusSnapshot? {
        element = nil
        guard let front = NSWorkspace.shared.frontmostApplication else { return nil }
        var s = FocusSnapshot(app: front.bundleIdentifier ?? front.localizedName ?? "?")
        s.secureInput = IsSecureEventInputEnabled()
        if front.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            s.ownApp = true
            s.ownField = Self.ownField()
            return s
        }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.25)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let raw = focused, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return s }
        let el = raw as! AXUIElement
        AXUIElementSetMessagingTimeout(el, 0.25)
        element = el
        s.role = Self.string(el, kAXRoleAttribute)
        s.subrole = Self.string(el, kAXSubroleAttribute)
        s.inWeb = Self.insideWebPage(el)
        var settable: DarwinBoolean = false
        if AXUIElementIsAttributeSettable(el, kAXSelectedTextAttribute as CFString, &settable) == .success {
            s.canSetSelectedText = settable.boolValue
        }
        let now = Self.measure(el)
        s.length = now.length
        s.selection = now.selection
        if let sel = now.selection, sel.location > 0 {
            s.before = Self.text(el, in: NSRange(location: sel.location - 1, length: 1))
        }
        return s
    }

    func setSelectedText(_ text: String) -> Bool {
        guard let element else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString) == .success
    }

    func measure() -> (length: Int?, selection: NSRange?) {
        guard let element else { return (nil, nil) }
        return Self.measure(element)
    }

    private static func measure(_ el: AXUIElement) -> (length: Int?, selection: NSRange?) {
        var count: CFTypeRef?
        var length: Int?
        if AXUIElementCopyAttributeValue(el, kAXNumberOfCharactersAttribute as CFString, &count) == .success {
            length = (count as? NSNumber)?.intValue
        }
        if length == nil, let value = string(el, kAXValueAttribute) { length = (value as NSString).length }
        var range: CFTypeRef?
        var selection: NSRange?
        if AXUIElementCopyAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, &range) == .success,
           let raw = range, CFGetTypeID(raw) == AXValueGetTypeID() {
            var r = CFRange()
            if AXValueGetValue(raw as! AXValue, .cfRange, &r) { selection = NSRange(location: r.location, length: r.length) }
        }
        return (length, selection)
    }

    private static func insideWebPage(_ el: AXUIElement) -> Bool {
        var node = el
        for _ in 0..<16 {
            if string(node, kAXRoleAttribute) == "AXWebArea" { return true }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(node, kAXParentAttribute as CFString, &parent) == .success,
                  let raw = parent, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return false }
            node = raw as! AXUIElement
        }
        return false
    }

    private static func string(_ el: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func text(_ el: AXUIElement, in range: NSRange) -> String? {
        var r = CFRange(location: range.location, length: range.length)
        guard let param = AXValueCreate(.cfRange, &r) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(el, kAXStringForRangeParameterizedAttribute as CFString, param, &value) == .success
        else { return nil }
        return value as? String
    }

    private static func ownField() -> FocusSnapshot.OwnField {
        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isEditable else { return .none }
        return editor.delegate is NSSecureTextField ? .secure : .text
    }
}

// MARK: - Pasteboard and ⌘V

@MainActor
final class SystemPasteboard: PasteTarget {
    static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    static let generated = NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType")
    static let markers = [transient, concealed, generated]

    private let board: NSPasteboard
    init(_ board: NSPasteboard = .general) { self.board = board }

    var changeCount: Int { board.changeCount }

    func save() -> [[String: Data]] {
        (board.pasteboardItems ?? []).map { item in
            var saved: [String: Data] = [:]
            for type in item.types { if let data = item.data(forType: type) { saved[type.rawValue] = data } }
            return saved
        }
    }

    func put(_ text: String, transient: Bool) -> Int {
        board.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        if transient { Self.markers.forEach { item.setData(Data(), forType: $0) } }
        board.writeObjects([item])
        return board.changeCount
    }

    func restore(_ items: [[String: Data]]) {
        board.clearContents()
        let restored = items.map { saved -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in saved { item.setData(data, forType: NSPasteboard.PasteboardType(type)) }
            return item
        }
        if !restored.isEmpty { board.writeObjects(restored) }
    }

    func pressPaste() -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let key = CGKeyCode(KeyLayout.code(for: "v") ?? kVK_ANSI_V)
        let source = CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else { return false }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }
}

enum KeyLayout {
    static func code(for character: Character) -> Int? {
        let wanted = String(character).lowercased()
        for code in 0..<128 where Shortcut.keyName(code).lowercased() == wanted { return code }
        return nil
    }
}

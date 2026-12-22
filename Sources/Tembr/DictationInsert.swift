import AppKit
import ApplicationServices
import Carbon.HIToolbox

// MARK: - Where the cursor is

struct FocusElement: Equatable {
    let raw: AXUIElement

    static func == (a: FocusElement, b: FocusElement) -> Bool { CFEqual(a.raw, b.raw) }
}

struct FocusTarget: Equatable {
    var pid: pid_t?
    var element: FocusElement?
    var text = false

    func differs(from now: FocusTarget) -> Bool {
        if let pid, let other = now.pid, pid != other { return true }
        guard let element, let other = now.element, element != other else { return false }
        return text && now.text
    }
}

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
    var pid: pid_t?
    var element: FocusElement?
    var electron = false

    enum OwnField: Equatable { case none, text, secure }

    var isPassword: Bool {
        subrole == InsertPlanner.secureRole || role == InsertPlanner.secureRole || ownField == .secure
    }

    var target: FocusTarget { FocusTarget(pid: pid, element: element, text: InsertPlanner.isText(role: role, subrole: subrole)) }

    var remote: Bool { InsertPlanner.isRemote(app ?? "") }

    var slowPaste: Bool { inWeb || electron || InsertPlanner.browsers.contains(app ?? "") }
}

enum InsertPlan: Equatable {
    case accessibility
    case paste
    case keepReady(KeepReason)
    case refuse

    enum KeepReason: Equatable { case noPermission, nothingFocused, notText, moved, secureInput, notTaken, heldTooLong, remote, notFront }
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
    static let browsers: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome", "com.google.Chrome.canary",
        "org.chromium.Chromium", "org.mozilla.firefox", "com.microsoft.edgemac", "company.thebrowser.Browser",
        "com.brave.Browser", "com.operasoftware.Opera", "com.vivaldi.Vivaldi",
    ]
    static let remoteApps: Set<String> = [
        "com.microsoft.rdc.macos", "com.microsoft.rdc.osx.beta", "com.microsoft.rdc.mac", "com.apple.ScreenSharing",
        "com.vmware.fusion", "com.vmware.horizon", "com.omnissa.horizon.client.mac", "com.utmapp.UTM",
        "org.virtualbox.app.VirtualBoxVM", "com.citrix.receiver.icaviewer.mac", "com.p5sys.jump.mac.viewer",
        "com.edovia.screens.mac", "com.edovia.screens5.mac", "com.philandro.anydesk", "com.teamviewer.TeamViewer",
        "com.realvnc.vncviewer", "com.amazon.workspaces", "com.lemonmojo.RoyalTSX.App",
    ]

    static func isRemote(_ app: String) -> Bool { remoteApps.contains(app) || app.hasPrefix("com.parallels.") }

    static func isText(role: String?, subrole: String?) -> Bool {
        guard let role else { return false }
        return textRoles.contains(role) || subrole == "AXSearchField"
    }

    static func plan(_ focus: FocusSnapshot?, trusted: Bool, expected: FocusTarget? = nil) -> InsertPlan {
        guard trusted else { return .keepReady(.noPermission) }
        guard let focus, focus.app != nil || focus.ownApp else { return .keepReady(.nothingFocused) }
        if let expected, expected.differs(from: focus.target) { return .keepReady(.moved) }
        if focus.isPassword { return .refuse }
        if focus.secureInput { return .keepReady(.secureInput) }
        if focus.remote { return .keepReady(.remote) }
        if focus.ownApp { return focus.ownField == .text ? .paste : .keepReady(.notText) }
        guard let role = focus.role else { return .paste }
        let text = isText(role: role, subrole: focus.subrole)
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

// MARK: - Whether Tembr may read the clipboard

enum ClipboardRead: Equatable {
    case allowed, wouldAsk, denied

    static func decide(behavior: Int?, major: Int, freeHere: Bool) -> ClipboardRead {
        switch behavior {
        case nil, 2: return .allowed
        case 3: return .denied
        case 1: return .wouldAsk
        default: return major < 26 || freeHere ? .allowed : .wouldAsk
        }
    }
}

enum ClipboardHolds: Equatable { case nothing, tembr, other }

enum ClipboardAsk: Equatable {
    case read, copyFirst, openSettings

    static func next(behavior: Int?, holds: ClipboardHolds) -> ClipboardAsk {
        guard behavior == 0 else { return .openSettings }
        return holds == .other ? .read : .copyFirst
    }
}

// MARK: - When the clipboard comes back after a paste

enum PasteClock {
    static let settle = 0.3
    static let soonest = 0.6
    static let soonestSlow = 1.5
    static let limit = 3.0
    static let limitSlow = 5.0
    static let recheck = 0.1

    static func limit(slow: Bool) -> Double { slow ? limitSlow : limit }

    static func restoreDelay(readAfter: Double, slow: Bool) -> Double {
        max(settle, (slow ? soonestSlow : soonest) - readAfter)
    }

    static let concealed = "org.nspasteboard.ConcealedType"

    static func keepable(_ items: [[String: Data]]) -> Bool {
        !items.contains { $0.keys.contains(concealed) }
    }
}

// MARK: - The parts of macOS the inserter touches

@MainActor
protocol FocusSource: AnyObject {
    var trusted: Bool { get }
    func snapshot() -> FocusSnapshot?
    func target() -> FocusTarget?
    func setSelectedText(_ text: String) -> Bool
    func measure() -> (length: Int?, selection: NSRange?)
}

@MainActor
protocol PasteTarget: AnyObject {
    var changeCount: Int { get }
    var reading: ClipboardRead { get }
    var behavior: Int? { get }
    var holds: ClipboardHolds { get }
    func readOnce() -> ClipboardRead
    func save() -> [[String: Data]]?
    func put(_ text: String) -> Int
    func offer(_ text: String, onRead: @escaping @MainActor () -> Void) -> Int
    func restore(_ items: [[String: Data]])
    func pressPaste() -> Bool
    func forget()
}

// MARK: - Putting the text in

@MainActor
final class TextInserter {
    enum Outcome: Equatable {
        case typed
        case pasted(kept: Bool)
        case copied(InsertPlan.KeepReason)
        case refused
    }

    static let checkAfter = 0.06

    private final class Paste {
        let text: String
        let saved: [[String: Data]]?
        let slow: Bool
        let at: Date
        let before: FocusSnapshot?
        var mine = 0
        var read = false

        init(text: String, saved: [[String: Data]]?, slow: Bool, at: Date, before: FocusSnapshot?) {
            self.text = text
            self.saved = saved
            self.slow = slow
            self.at = at
            self.before = before?.length == nil ? nil : before
        }
    }

    let focus: FocusSource
    let board: PasteTarget
    var later: (Double, @escaping @MainActor () -> Void) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { work() } }
    }
    var clock: () -> Date = { Date() }
    private var current: Paste?

    init(focus: FocusSource, board: PasteTarget) {
        self.focus = focus
        self.board = board
    }

    func target() -> FocusTarget? { focus.target() }

    func insert(_ raw: String, expecting expected: FocusTarget? = nil, done: @escaping @MainActor (Outcome) -> Void) {
        let snapshot = focus.trusted ? focus.snapshot() : nil
        let plan = InsertPlanner.plan(snapshot, trusted: focus.trusted, expected: expected)
        let text = DictationSpacing.adjust(raw, after: snapshot?.before)
        let slow = snapshot?.slowPaste ?? false
        debugLog("dictation: insert plan \(plan) role=\(snapshot?.role ?? "-")\(slow ? " slow" : "") \(text.count) chars")
        switch plan {
        case .refuse:
            done(.refused)
        case .keepReady(let reason):
            done(keep(raw, reason))
        case .paste:
            paste(text, slow: slow, before: snapshot, done: done)
        case .accessibility:
            guard let snapshot, focus.setSelectedText(text) else { paste(text, slow: slow, before: snapshot, done: done); return }
            later(Self.checkAfter) { [self] in
                let now = focus.measure()
                if InsertPlanner.inserted(before: snapshot, length: now.length, selection: now.selection) {
                    done(.typed)
                } else {
                    debugLog("dictation: the app ignored the text, pasting instead")
                    paste(text, slow: slow, before: snapshot, done: done)
                }
            }
        }
    }

    func keep(_ text: String, _ reason: InsertPlan.KeepReason) -> Outcome {
        current = nil
        _ = board.put(text)
        return .copied(reason)
    }

    func forget() {
        if let run = current, board.changeCount == run.mine {
            if let saved = run.saved { board.restore(saved) } else { _ = board.put(run.text) }
        }
        current = nil
        board.forget()
    }

    private func giveBack() -> [[String: Data]]? {
        defer { current = nil }
        if let last = current, board.changeCount == last.mine { return last.saved }
        guard board.reading == .allowed, let items = board.save() else { return nil }
        return PasteClock.keepable(items) ? items : nil
    }

    private func paste(_ text: String, slow: Bool, before: FocusSnapshot?, done: @escaping @MainActor (Outcome) -> Void) {
        let run = Paste(text: text, saved: giveBack(), slow: slow, at: clock(), before: before)
        current = run
        run.mine = board.offer(text) { [weak self, weak run] in
            guard let self, let run else { return }
            self.taken(run, done: done)
        }
        guard board.pressPaste() else {
            current = nil
            _ = board.put(text)
            done(.copied(.noPermission))
            return
        }
        later(PasteClock.limit(slow: slow)) { [weak self] in
            guard let self, self.current === run, !run.read else { return }
            self.current = nil
            debugLog("dictation: no app took the pasted text")
            if self.board.changeCount == run.mine { _ = self.board.put(text) }
            done(.copied(.notTaken))
        }
    }

    private func taken(_ run: Paste, done: @escaping @MainActor (Outcome) -> Void) {
        guard current === run, !run.read else { return }
        run.read = true
        let after = clock().timeIntervalSince(run.at)
        debugLog(String(format: "dictation: the app took the text %.2f s after ⌘V", after))
        done(.pasted(kept: run.saved == nil))
        guard let saved = run.saved else { current = nil; return }
        later(PasteClock.restoreDelay(readAfter: after, slow: run.slow)) { [weak self] in self?.restoreWhenInserted(saved, after: run) }
    }

    private func restoreWhenInserted(_ saved: [[String: Data]], after run: Paste) {
        guard current === run else { return }
        if let before = run.before, clock().timeIntervalSince(run.at) < PasteClock.limit(slow: run.slow) {
            let now = focus.measure()
            if !InsertPlanner.inserted(before: before, length: now.length, selection: now.selection) {
                later(PasteClock.recheck) { [weak self] in self?.restoreWhenInserted(saved, after: run) }
                return
            }
        }
        current = nil
        if board.changeCount == run.mine { board.restore(saved) }
    }
}

// MARK: - Accessibility

@MainActor
final class SystemFocus: FocusSource {
    private var element: AXUIElement?
    private static var electron: [String: Bool] = [:]

    var trusted: Bool { AXIsProcessTrusted() }

    static func ask() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    static func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func target() -> FocusTarget? {
        guard let front = NSWorkspace.shared.frontmostApplication else { return nil }
        var t = FocusTarget(pid: front.processIdentifier)
        guard trusted, front.processIdentifier != ProcessInfo.processInfo.processIdentifier, let el = Self.focused() else { return t }
        t.element = FocusElement(raw: el)
        t.text = InsertPlanner.isText(role: Self.string(el, kAXRoleAttribute), subrole: Self.string(el, kAXSubroleAttribute))
        return t
    }

    func snapshot() -> FocusSnapshot? {
        element = nil
        guard let front = NSWorkspace.shared.frontmostApplication else { return nil }
        var s = FocusSnapshot(app: front.bundleIdentifier ?? front.localizedName ?? "?")
        s.pid = front.processIdentifier
        s.secureInput = IsSecureEventInputEnabled()
        if front.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            s.ownApp = true
            s.ownField = Self.ownField()
            return s
        }
        s.electron = Self.isElectron(front)
        guard let el = Self.focused() else { return s }
        element = el
        s.element = FocusElement(raw: el)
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

    private static func focused() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.25)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let raw = focused, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let el = raw as! AXUIElement
        AXUIElementSetMessagingTimeout(el, 0.25)
        return el
    }

    private static func isElectron(_ app: NSRunningApplication) -> Bool {
        guard let url = app.bundleURL else { return false }
        if let known = electron[url.path] { return known }
        let found = FileManager.default.fileExists(atPath: url.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path)
        electron[url.path] = found
        return found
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
    static let concealed = NSPasteboard.PasteboardType(PasteClock.concealed)
    static let generated = NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType")
    static let markers = [transient, concealed, generated]
    static let own = NSPasteboard.PasteboardType("com.tembrvoice.dictation")
    static let saveSeconds = 0.5
    static let saveBytes = 32 << 20
    static let freeKey = "dictationClipboardFreeOn"

    private final class Offer: NSObject, NSPasteboardItemDataProvider {
        let text: String
        private let lock = NSLock()
        private var onRead: (@MainActor () -> Void)?
        private var onFinished: (@MainActor () -> Void)?

        init(text: String, onRead: @escaping @MainActor () -> Void, onFinished: @escaping @MainActor () -> Void) {
            self.text = text
            self.onRead = onRead
            self.onFinished = onFinished
        }

        private static func onMain(_ work: @escaping @MainActor () -> Void) {
            if Thread.isMainThread {
                MainActor.assumeIsolated { work() }
            } else {
                DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
            }
        }

        func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
            item.setString(text, forType: type)
            guard let read = lock.withLock({ () -> (@MainActor () -> Void)? in
                defer { onRead = nil }
                return onRead
            }) else { return }
            Self.onMain(read)
        }

        func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {
            guard let finished = lock.withLock({ () -> (@MainActor () -> Void)? in
                defer { onFinished = nil }
                return onFinished
            }) else { return }
            Self.onMain(finished)
        }
    }

    private let board: NSPasteboard
    private let defaults: UserDefaults
    private var current: (number: Int, offer: Offer)?
    private var offers = 0
    private var lastWrite: Int?

    init(_ board: NSPasteboard = .general, defaults: UserDefaults = .standard) {
        self.board = board
        self.defaults = defaults
    }

    static var system: String { ProcessInfo.processInfo.operatingSystemVersionString }

    var changeCount: Int { board.changeCount }

    var behavior: Int? {
        guard #available(macOS 15.4, *) else { return nil }
        return board.accessBehavior.rawValue
    }

    var reading: ClipboardRead {
        ClipboardRead.decide(behavior: behavior, major: ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
                             freeHere: defaults.string(forKey: Self.freeKey) == Self.system)
    }

    var holds: ClipboardHolds {
        let items = board.pasteboardItems ?? []
        guard items.contains(where: { !$0.types.isEmpty }) else { return .nothing }
        if board.changeCount == lastWrite { return .tembr }
        return items.contains { $0.types.contains(Self.own) } ? .tembr : .other
    }

    func readOnce() -> ClipboardRead {
        guard behavior == 0, holds == .other else { return reading }
        let first = board.pasteboardItems?.first
        let data = first.flatMap { item in item.types.first.flatMap { item.data(forType: $0) } }
        if data != nil, behavior == 0 { defaults.set(Self.system, forKey: Self.freeKey) }
        return reading
    }

    func save() -> [[String: Data]]? {
        let started = Date()
        var bytes = 0
        var out: [[String: Data]] = []
        for item in board.pasteboardItems ?? [] {
            var saved: [String: Data] = [:]
            for type in item.types {
                guard Date().timeIntervalSince(started) < Self.saveSeconds, bytes < Self.saveBytes else {
                    debugLog("dictation: the clipboard is too big to keep")
                    return nil
                }
                if let data = item.data(forType: type) {
                    saved[type.rawValue] = data
                    bytes += data.count
                }
            }
            if saved.isEmpty && !item.types.isEmpty { return nil }
            out.append(saved)
        }
        return out
    }

    func put(_ text: String) -> Int {
        board.clearContents()
        board.setString(text, forType: .string)
        board.setData(Data(), forType: Self.own)
        lastWrite = board.changeCount
        return board.changeCount
    }

    func offer(_ text: String, onRead: @escaping @MainActor () -> Void) -> Int {
        _ = board.prepareForNewContents(with: .currentHostOnly)
        offers += 1
        let number = offers
        let offer = Offer(text: text, onRead: onRead) { [weak self] in
            if self?.current?.number == number { self?.current = nil }
        }
        current = (number, offer)
        let item = NSPasteboardItem()
        item.setDataProvider(offer, forTypes: [.string])
        (Self.markers + [Self.own]).forEach { item.setData(Data(), forType: $0) }
        board.writeObjects([item])
        lastWrite = board.changeCount
        return board.changeCount
    }

    var holdsOffer: Bool { current != nil }

    func forget() { current = nil }

    func restore(_ items: [[String: Data]]) {
        _ = board.prepareForNewContents(with: .currentHostOnly)
        let restored = items.map { saved -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in saved { item.setData(data, forType: NSPasteboard.PasteboardType(type)) }
            return item
        }
        if !restored.isEmpty { board.writeObjects(restored) }
        lastWrite = board.changeCount
    }

    func pressPaste() -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let key = CGKeyCode(KeyLayout.commandCode(for: "v") ?? kVK_ANSI_V)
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

// MARK: - Which key gives ⌘V on this layout

enum KeyLayout {
    static func commandCode(for character: Character) -> Int? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() else { return nil }
        return commandCode(for: character, in: source)
    }

    static func commandCode(for character: Character, in source: TISInputSource) -> Int? {
        guard let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        let wanted = String(character).lowercased()
        return data.withUnsafeBytes { raw -> Int? in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
            for code in 0..<128 where typed(layout, code: code, command: true) == wanted { return code }
            return nil
        }
    }

    static func typed(_ layout: UnsafePointer<UCKeyboardLayout>, code: Int, command: Bool) -> String? {
        var dead: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let modifiers = command ? UInt32((cmdKey >> 8) & 0xFF) : 0
        let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDown), modifiers, UInt32(LMGetKbdType()),
                                    OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, chars.count, &length, &chars)
        guard status == noErr, length > 0 else { return nil }
        return String(utf16CodeUnits: chars, count: length).lowercased()
    }
}

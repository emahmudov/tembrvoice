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
    var window: String?
    var electron = false
    var stalled = false
    var windowStalled = false

    enum Change: Equatable { case same, moved, unknown }

    func change(to now: FocusTarget) -> Change {
        if let pid, let other = now.pid, pid != other { return .moved }
        if electron {
            if windowStalled || now.windowStalled { return .unknown }
            if window.map(InsertPlanner.windowName) != now.window.map(InsertPlanner.windowName) { return .moved }
        }
        guard text, let element else { return .same }
        guard let other = now.element else { return electron && !now.stalled ? .moved : .same }
        return element == other ? .same : .moved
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
    var window: String?
    var page: String?
    var editor = false
    var stalled = false
    var windowStalled = false

    enum OwnField: Equatable { case none, text, secure }

    var isPassword: Bool {
        subrole == InsertPlanner.secureRole || role == InsertPlanner.secureRole || ownField == .secure
    }

    var target: FocusTarget {
        FocusTarget(pid: pid, element: element, text: InsertPlanner.isText(role: role, subrole: subrole), window: window, electron: electron,
                    stalled: stalled, windowStalled: windowStalled)
    }

    var remote: Bool { InsertPlanner.isRemote(app ?? "") || InsertPlanner.remotePages.contains(page ?? "") }

    var hiddenInput: Bool { editor || InsertPlanner.hiddenInputPages.contains(page ?? "") }

    var slowPaste: Bool { inWeb || electron || InsertPlanner.browsers.contains(app ?? "") }
}

struct FocusReading: Equatable {
    var length: Int?
    var selection: NSRange?
    var stalled = false
}

enum InsertPlan: Equatable {
    case accessibility
    case paste
    case keepReady(KeepReason)
    case refuse

    enum KeepReason: Equatable { case noPermission, nothingFocused, notText, moved, noAnswer, secureInput, notTaken, heldTooLong, remote, notFront }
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
        "tv.parsec.www", "com.carriez.rustdesk", "com.splashtop.stb.macosx", "com.splashtop.stp.macosx",
        "com.apple.RemoteDesktop", "com.google.Chrome.app.cmkncekebbebpfilplodngbpllndjkfo",
    ]
    static let remotePrefixes = ["com.parallels.", "com.nomachine."]
    static let remotePages: Set<String> = ["remotedesktop.google.com"]
    static let hiddenInputPages: Set<String> = ["docs.google.com", "vscode.dev", "insiders.vscode.dev", "github.dev"]

    static func isRemote(_ app: String) -> Bool { remoteApps.contains(app) || remotePrefixes.contains(where: app.hasPrefix) }

    static func windowName(_ title: String) -> String {
        var name = title.trimmingCharacters(in: .whitespaces)
        while let marker = name.range(of: #"^([*!•●◦]|\(\d+\+?\)|\[\d+\+?\])\s*"#, options: .regularExpression) { name.removeSubrange(marker) }
        return name
    }

    static func isText(role: String?, subrole: String?) -> Bool {
        guard let role else { return false }
        return textRoles.contains(role) || subrole == "AXSearchField"
    }

    static func plan(_ focus: FocusSnapshot?, trusted: Bool, expected: FocusTarget? = nil) -> InsertPlan {
        guard trusted else { return .keepReady(.noPermission) }
        guard let focus, focus.app != nil || focus.ownApp else { return .keepReady(.nothingFocused) }
        switch expected?.change(to: focus.target) {
        case .moved: return .keepReady(.moved)
        case .unknown: return .keepReady(.noAnswer)
        case .same, nil: break
        }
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

    static func wakes(_ focus: FocusSnapshot?, plan: InsertPlan) -> Bool {
        guard let focus, focus.pid != nil, focus.electron, !focus.editor, plan == .paste else { return false }
        return !isText(role: focus.role, subrole: focus.subrole)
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
    static let recheck = 0.25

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
    func prepare(_ done: @escaping @MainActor (FocusTarget?) -> Void)
    func wake(_ pid: pid_t)
    func setSelectedText(_ text: String) -> Bool
    func measure() -> FocusReading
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
        let wake: pid_t?
        var mine = 0
        var read = false

        init(text: String, saved: [[String: Data]]?, slow: Bool, at: Date, before: FocusSnapshot?, wake: pid_t?) {
            self.text = text
            self.saved = saved
            self.slow = slow
            self.at = at
            self.before = before?.length == nil || before?.hiddenInput == true ? nil : before
            self.wake = wake
        }
    }

    let focus: FocusSource
    let board: PasteTarget
    var later: (Double, @escaping @MainActor () -> Void) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { work() } }
    }
    var clock: () -> Date = { Date() }
    private var current: Paste?
    private var epoch = 0

    init(focus: FocusSource, board: PasteTarget) {
        self.focus = focus
        self.board = board
    }

    func target() -> FocusTarget? { focus.target() }

    func prepare(_ done: @escaping @MainActor (FocusTarget?) -> Void) { focus.prepare(done) }

    func insert(_ raw: String, expecting expected: FocusTarget? = nil, done: @escaping @MainActor (Outcome) -> Void) {
        let snapshot = focus.trusted ? focus.snapshot() : nil
        let plan = InsertPlanner.plan(snapshot, trusted: focus.trusted, expected: expected)
        let text = DictationSpacing.adjust(raw, after: snapshot?.before)
        let slow = snapshot?.slowPaste ?? false
        debugLog("dictation: insert plan \(plan) role=\(snapshot?.role ?? "-")\(slow ? " slow" : "")\(snapshot?.hiddenInput == true ? " hidden input" : "")\(snapshot?.stalled == true ? " stalled" : "") \(text.count) chars")
        switch plan {
        case .refuse:
            done(.refused)
        case .keepReady(let reason):
            done(keep(raw, reason))
        case .paste:
            paste(text, slow: slow, before: snapshot, wake: InsertPlanner.wakes(snapshot, plan: plan) ? snapshot?.pid : nil, done: done)
        case .accessibility:
            guard let snapshot, focus.setSelectedText(text) else { paste(text, slow: slow, before: snapshot, done: done); return }
            let started = epoch
            later(Self.checkAfter) { [self] in
                guard epoch == started else { return }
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
        epoch += 1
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

    private func paste(_ text: String, slow: Bool, before: FocusSnapshot?, wake: pid_t? = nil, done: @escaping @MainActor (Outcome) -> Void) {
        let run = Paste(text: text, saved: giveBack(), slow: slow, at: clock(), before: before, wake: wake)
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
        if let pid = run.wake { focus.wake(pid) }
        guard let saved = run.saved else { current = nil; return }
        later(PasteClock.restoreDelay(readAfter: after, slow: run.slow)) { [weak self] in self?.restoreWhenInserted(saved, after: run) }
    }

    private func restoreWhenInserted(_ saved: [[String: Data]], after run: Paste) {
        guard current === run else { return }
        if let before = run.before, clock().timeIntervalSince(run.at) < PasteClock.limit(slow: run.slow) {
            let now = focus.measure()
            if now.stalled {
                debugLog("dictation: the app is slow to answer, the clipboard comes back without waiting for the field")
            } else if before.length == 0 && now.length == 0 {
                debugLog("dictation: the field stays empty after pasting, the clipboard comes back now")
            } else if !InsertPlanner.inserted(before: before, length: now.length, selection: now.selection) {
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
    struct Kind {
        var electron = false
        var editor = false
    }

    private final class Found: @unchecked Sendable {
        var target: FocusTarget?
    }

    private var element: AXUIElement?
    private static var kinds: [String: Kind] = [:]
    nonisolated static let queue = DispatchQueue(label: Brand.label("focus"), qos: .userInitiated)

    var trusted: Bool { AXIsProcessTrusted() }

    static func ask() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    static func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    static func kind(of app: NSRunningApplication) -> Kind {
        guard let url = app.bundleURL else { return Kind() }
        if let known = kinds[url.path] { return known }
        let files = FileManager.default
        let found = Kind(electron: files.fileExists(atPath: url.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path),
                         editor: files.fileExists(atPath: url.appendingPathComponent("Contents/Resources/app/out/vs/workbench").path))
        kinds[url.path] = found
        return found
    }

    nonisolated static func read(pid: pid_t, kind: Kind) -> FocusTarget {
        var t = FocusTarget(pid: pid, electron: kind.electron)
        if kind.electron {
            let title = AXRead()
            t.window = title.windowTitle(pid)
            guard !title.stalled else {
                t.windowStalled = true
                t.stalled = true
                return t
            }
        }
        let read = AXRead()
        if let el = read.focused() {
            t.element = FocusElement(raw: el)
            t.text = InsertPlanner.isText(role: read.string(el, kAXRoleAttribute), subrole: read.string(el, kAXSubroleAttribute))
        }
        t.stalled = read.stalled
        return t
    }

    func target() -> FocusTarget? {
        guard let front = NSWorkspace.shared.frontmostApplication else { return nil }
        let kind = Self.kind(of: front)
        guard trusted, front.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            return FocusTarget(pid: front.processIdentifier, electron: kind.electron)
        }
        return Self.read(pid: front.processIdentifier, kind: kind)
    }

    func prepare(_ done: @escaping @MainActor (FocusTarget?) -> Void) {
        guard let front = NSWorkspace.shared.frontmostApplication else { return done(nil) }
        let pid = front.processIdentifier, kind = Self.kind(of: front)
        guard trusted, pid != ProcessInfo.processInfo.processIdentifier else { return done(FocusTarget(pid: pid, electron: kind.electron)) }
        let found = Found()
        Self.queue.async {
            found.target = Self.read(pid: pid, kind: kind)
            DispatchQueue.main.async { MainActor.assumeIsolated { done(found.target) } }
        }
    }

    func wake(_ pid: pid_t) {
        guard trusted, ElectronAccess.needed(pid) else { return }
        let name = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "?"
        Self.queue.async {
            guard ElectronAccess.turnOn(pid) else { return }
            DispatchQueue.main.async { debugLog("dictation: turned on accessibility in \(name) so Tembr can see where the next dictation goes") }
        }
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
        let kind = Self.kind(of: front)
        s.electron = kind.electron
        s.editor = kind.editor
        if kind.electron {
            let title = AXRead()
            s.window = title.windowTitle(front.processIdentifier)
            guard !title.stalled else {
                s.windowStalled = true
                s.stalled = true
                debugLog("dictation: the app was slow to answer, Tembr doesn't know which window is in front")
                return s
            }
        }
        let read = AXRead()
        guard let el = read.focused() else {
            s.stalled = read.stalled
            if read.stalled { debugLog("dictation: the app was slow to answer, Tembr doesn't know where the cursor is") }
            return s
        }
        element = el
        s.element = FocusElement(raw: el)
        s.role = read.string(el, kAXRoleAttribute)
        s.subrole = read.string(el, kAXSubroleAttribute)
        let page = read.webPage(el)
        s.inWeb = page.inWeb
        s.page = page.host
        s.canSetSelectedText = read.settable(el, kAXSelectedTextAttribute)
        let now = read.measure(el)
        s.length = now.length
        s.selection = now.selection
        if let sel = now.selection, sel.location > 0 {
            s.before = read.text(el, in: NSRange(location: sel.location - 1, length: 1))
        }
        s.stalled = read.stalled
        if read.stalled { debugLog("dictation: the app was slow to answer, Tembr read less about the field") }
        return s
    }

    func setSelectedText(_ text: String) -> Bool {
        guard let element else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString) == .success
    }

    func measure() -> FocusReading {
        guard let element else { return FocusReading() }
        return AXRead().measure(element)
    }

    private static func ownField() -> FocusSnapshot.OwnField {
        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isEditable else { return .none }
        return editor.delegate is NSSecureTextField ? .secure : .text
    }
}

// MARK: - Reading another app, stopping at its first timeout

final class AXRead {
    static let timeout: Float = 0.25
    static let budget = 0.5
    private let started = Date()
    private(set) var stalled = false

    private var open: Bool {
        if !stalled, Date().timeIntervalSince(started) > Self.budget { stalled = true }
        return !stalled
    }

    private func note(_ result: AXError) -> Bool {
        if result == .cannotComplete { stalled = true }
        return result == .success
    }

    func value(_ el: AXUIElement, _ attribute: String) -> CFTypeRef? {
        guard open else { return nil }
        var value: CFTypeRef?
        return note(AXUIElementCopyAttributeValue(el, attribute as CFString, &value)) ? value : nil
    }

    func element(_ el: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let raw = value(el, attribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let found = raw as! AXUIElement
        AXUIElementSetMessagingTimeout(found, Self.timeout)
        return found
    }

    func string(_ el: AXUIElement, _ attribute: String) -> String? { value(el, attribute) as? String }

    func focused() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, Self.timeout)
        return element(system, kAXFocusedUIElementAttribute)
    }

    func windowTitle(_ pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Self.timeout)
        return element(app, kAXFocusedWindowAttribute).flatMap { string($0, kAXTitleAttribute) }
    }

    func settable(_ el: AXUIElement, _ attribute: String) -> Bool {
        guard open else { return false }
        var settable: DarwinBoolean = false
        return note(AXUIElementIsAttributeSettable(el, attribute as CFString, &settable)) && settable.boolValue
    }

    func measure(_ el: AXUIElement) -> FocusReading {
        var out = FocusReading()
        out.length = (value(el, kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue
        if let raw = value(el, kAXSelectedTextRangeAttribute), CFGetTypeID(raw) == AXValueGetTypeID() {
            var r = CFRange()
            if AXValueGetValue(raw as! AXValue, .cfRange, &r) { out.selection = NSRange(location: r.location, length: r.length) }
        }
        out.stalled = stalled
        return out
    }

    func webPage(_ el: AXUIElement) -> (inWeb: Bool, host: String?) {
        var node = el
        for _ in 0..<16 {
            if string(node, kAXRoleAttribute) == "AXWebArea" { return (true, (value(node, kAXURLAttribute) as? URL)?.host) }
            guard let parent = element(node, kAXParentAttribute) else { return (false, nil) }
            node = parent
        }
        return (false, nil)
    }

    func text(_ el: AXUIElement, in range: NSRange) -> String? {
        guard open else { return nil }
        var r = CFRange(location: range.location, length: range.length)
        guard let param = AXValueCreate(.cfRange, &r) else { return nil }
        var value: CFTypeRef?
        return note(AXUIElementCopyParameterizedAttributeValue(el, kAXStringForRangeParameterizedAttribute as CFString, param, &value))
            ? value as? String : nil
    }
}

// MARK: - Electron apps show their text fields only when asked

enum ElectronAccess {
    static let attribute = "AXManualAccessibility"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var done: Set<pid_t> = []

    static func needed(_ pid: pid_t) -> Bool { lock.withLock { !done.contains(pid) } }

    static func turnOn(_ pid: pid_t, using call: (pid_t) -> AXError = ElectronAccess.ask) -> Bool {
        guard needed(pid) else { return false }
        let result = call(pid)
        if result != .cannotComplete && result != .apiDisabled { lock.withLock { _ = done.insert(pid) } }
        return result == .success
    }

    static func ask(_ pid: pid_t) -> AXError {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, AXRead.timeout)
        return AXUIElementSetAttributeValue(app, attribute as CFString, kCFBooleanTrue)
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
        _ = board.prepareForNewContents(with: .currentHostOnly)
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

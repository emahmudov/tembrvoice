import AppKit
import Carbon.HIToolbox

// MARK: - Shortcut

struct Shortcut: Equatable {
    var keyCode: Int
    var modifiers: Int

    static let rightOption = Shortcut(keyCode: kVK_RightOption, modifiers: 0)
    static let defaultTalk = rightOption
    static let defaultToggle = Shortcut(keyCode: kVK_ANSI_S, modifiers: controlKey | optionKey)

    static let modifierBits: [Int: UInt64] = [
        kVK_Control: 0x01, kVK_Shift: 0x02, kVK_RightShift: 0x04, kVK_Command: 0x08, kVK_RightCommand: 0x10,
        kVK_Option: 0x20, kVK_RightOption: 0x40, kVK_RightControl: 0x2000, kVK_Function: 0x80_0000,
    ]
    static let modifierMask: UInt64 = modifierBits.values.reduce(0, |)
    static let soloNames: [Int: String] = [
        kVK_RightOption: "Right ⌥", kVK_Option: "Left ⌥", kVK_RightCommand: "Right ⌘", kVK_Command: "Left ⌘",
        kVK_RightControl: "Right ⌃", kVK_Control: "Left ⌃", kVK_Function: "fn",
    ]

    var isRightOption: Bool { self == .rightOption }
    var isSolo: Bool { modifiers == 0 && Shortcut.soloNames[keyCode] != nil }

    var stored: String { "\(keyCode):\(modifiers)" }

    init(keyCode: Int, modifiers: Int) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    init?(stored: String?) {
        let p = (stored ?? "").split(separator: ":").compactMap { Int($0) }
        guard p.count == 2 else { return nil }
        self.init(keyCode: p[0], modifiers: p[1])
    }

    init(keyCode: UInt16, flags: NSEvent.ModifierFlags) {
        var m = 0
        if flags.contains(.control) { m |= controlKey }
        if flags.contains(.option) { m |= optionKey }
        if flags.contains(.shift) { m |= shiftKey }
        if flags.contains(.command) { m |= cmdKey }
        self.init(keyCode: Int(keyCode), modifiers: m)
    }

    var keys: [String] {
        if isSolo, let name = Shortcut.soloNames[keyCode] { return [name] }
        var k: [String] = []
        if modifiers & controlKey != 0 { k.append("⌃") }
        if modifiers & optionKey != 0 { k.append("⌥") }
        if modifiers & shiftKey != 0 { k.append("⇧") }
        if modifiers & cmdKey != 0 { k.append("⌘") }
        k.append(Shortcut.keyName(keyCode))
        return k
    }

    var display: String { keys.joined(separator: " ") }

    private static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17",
        kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
    ]
    private static let named: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_Escape: "esc", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
    ]

    private static let nameLock = NSLock()
    nonisolated(unsafe) private static var names: [Int: String] = [:]

    static func keyName(_ code: Int) -> String {
        if let f = functionKeys[code] { return f }
        if let n = named[code] ?? soloNames[code] { return n }
        guard Thread.isMainThread else {
            nameLock.lock(); defer { nameLock.unlock() }
            return names[code] ?? "#\(code)"
        }
        let name = layoutName(code)
        nameLock.lock(); names[code] = name; nameLock.unlock()
        return name
    }

    private static func layoutName(_ code: Int) -> String {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "#\(code)" }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        var dead: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = data.withUnsafeBytes { raw -> OSStatus in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return -1 }
            return UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, chars.count, &length, &chars)
        }
        guard status == noErr, length > 0 else { return "#\(code)" }
        return String(utf16CodeUnits: chars, count: length).uppercased()
    }

    var typingProblem: String? {
        if isSolo || Shortcut.functionKeys[keyCode] != nil { return nil }
        if modifiers == 0 && Shortcut.modifierBits[keyCode] != nil { return "⇧ is for capital letters. Pick another key." }
        if modifiers & (controlKey | cmdKey) == 0 { return L("请包含 ⌃ 或 ⌘，否则会影响正常打字") }
        return nil
    }

    var isSystemShortcut: Bool {
        var unmanaged: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&unmanaged) == noErr, let list = unmanaged?.takeRetainedValue() as? [[String: Any]] else {
            return false
        }
        let mask = controlKey | optionKey | shiftKey | cmdKey
        return list.contains { hk in
            guard (hk["kHISymbolicHotKeyEnabled"] as? Bool) ?? false,
                  let code = (hk["kHISymbolicHotKeyCode"] as? NSNumber)?.intValue,
                  let mods = (hk["kHISymbolicHotKeyModifiers"] as? NSNumber)?.intValue else { return false }
            return code == keyCode && mods & mask == modifiers & mask
        }
    }
}

// MARK: - Key combination (Carbon)

final class HotKey {
    var onDown: (() -> Void)?
    var onUp: (() -> Void)?
    private(set) var shortcut: Shortcut
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let id: UInt32

    init(id: UInt32, shortcut: Shortcut) {
        self.id = id
        self.shortcut = shortcut
        var types = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, user in
            guard let event, let user else { return noErr }
            let hk = Unmanaged<HotKey>.fromOpaque(user).takeUnretainedValue()
            var hkID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hkID)
            guard hkID.id == hk.id else { return OSStatus(eventNotHandledErr) }
            if GetEventKind(event) == UInt32(kEventHotKeyPressed) { hk.onDown?() } else { hk.onUp?() }
            return noErr
        }, 2, &types, me, &handler)
    }

    deinit {
        unregister()
        if let handler { RemoveEventHandler(handler) }
    }

    var isRegistered: Bool { ref != nil }

    @discardableResult
    func register(_ shortcut: Shortcut? = nil) -> Bool {
        unregister()
        if let shortcut { self.shortcut = shortcut }
        let hkID = EventHotKeyID(signature: OSType(0x4C535542), id: id)
        let status = RegisterEventHotKey(UInt32(self.shortcut.keyCode), UInt32(self.shortcut.modifiers), hkID,
                                         GetApplicationEventTarget(), 0, &ref)
        if status != noErr {
            debugLog("hotkey \(self.shortcut.display) not registered: \(status)")
            ref = nil
            return false
        }
        return true
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
    }
}

// MARK: - One key held on its own

final class SoloKey {
    enum Change: Equatable { case down, up, cancel, none }

    var onDown: (() -> Void)?
    var onUp: (() -> Void)?
    var onCancel: (() -> Void)?
    var keyCode = kVK_RightOption
    private(set) var cancelKey: Int?
    private(set) var heardEvent = false

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var active = false

    static func change(key: Int, code: Int, flags: UInt64, active: Bool) -> Change {
        guard let bit = Shortcut.modifierBits[key] else { return .none }
        guard code == key else { return active ? .cancel : .none }
        if flags & bit == 0 { return active ? .up : .none }
        if active || flags & (Shortcut.modifierMask & ~bit) != 0 { return .none }
        return .down
    }

    static var allowed: Bool { CGPreflightListenEventAccess() }

    static func requestAccess() { _ = CGRequestListenEventAccess() }

    static func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    var isRunning: Bool { tap != nil }

    @discardableResult
    func start() -> Bool {
        if tap != nil { return true }
        guard SoloKey.allowed else { return false }
        let mask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue)
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                        eventsOfInterest: CGEventMask(mask), callback: { _, type, event, user in
            if let user { Unmanaged<SoloKey>.fromOpaque(user).takeUnretainedValue().handle(type, event) }
            return Unmanaged.passUnretained(event)
        }, userInfo: me) else {
            debugLog("talk key: event tap not created")
            return false
        }
        tap = t
        source = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        debugLog("talk key: listening for \(Shortcut(keyCode: keyCode, modifiers: 0).display)")
        return true
    }

    func forgetPress() {
        active = false
        cancelKey = nil
    }

    func stop() {
        if active { active = false; cancelKey = nil; onCancel?() }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        case .flagsChanged:
            heardEvent = true
            let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
            switch SoloKey.change(key: keyCode, code: code, flags: event.flags.rawValue, active: active) {
            case .down: active = true; onDown?()
            case .up: active = false; onUp?()
            case .cancel: active = false; cancelKey = code; onCancel?()
            case .none: break
            }
        case .keyDown:
            heardEvent = true
            if active { active = false; cancelKey = Int(event.getIntegerValueField(.keyboardEventKeycode)); onCancel?() }
        default:
            break
        }
    }
}

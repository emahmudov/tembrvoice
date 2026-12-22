import AppKit
import Carbon.HIToolbox

// MARK: - Dictation settings

@MainActor
final class DictationSettings: ObservableObject {
    private let defaults: UserDefaults

    @Published var enabled: Bool { didSet { defaults.set(enabled, forKey: "dictationEnabled") } }
    @Published var key: Shortcut { didSet { defaults.set(key.stored, forKey: "dictationKey") } }
    @Published var exactWords: Bool { didSet { defaults.set(exactWords, forKey: "dictationExactWords") } }
    @Published var language: String { didSet { if !adopting { defaults.set(language, forKey: "dictationLanguage") } } }
    @Published var writeIn: String { didSet { defaults.set(writeIn, forKey: "dictationWriteIn") } }
    @Published var sounds: Bool { didSet { defaults.set(sounds, forKey: "dictationSounds") } }

    init(defaults: UserDefaults = .standard, talkKey: Shortcut) {
        self.defaults = defaults
        enabled = defaults.bool(forKey: "dictationEnabled")
        key = Shortcut(stored: defaults.string(forKey: "dictationKey")) ?? DictationKeys.fallback(avoiding: talkKey)
        exactWords = defaults.bool(forKey: "dictationExactWords")
        language = defaults.string(forKey: "dictationLanguage") ?? ""
        writeIn = defaults.string(forKey: "dictationWriteIn") ?? ""
        sounds = defaults.object(forKey: "dictationSounds") as? Bool ?? true
    }

    private var adopting = false

    func adoptTalkLanguage(_ locale: String) {
        guard defaults.object(forKey: "dictationLanguage") == nil, language != locale,
              speakLanguages.contains(where: { $0.locale == locale }) else { return }
        adopting = true
        language = locale
        adopting = false
    }

    var mode: DictationMode { exactWords ? .exact : .smart }

    func setup(terms: [String]) -> DictationSetup {
        DictationSetup(mode: mode, languages: DictationSetup.languages(for: language), terms: terms)
    }

    var spokenName: String? {
        language.isEmpty ? nil : speakLanguages.first { $0.locale == language }?.name
    }

    var writeInName: String? {
        writeIn.isEmpty ? nil : Languages.name(of: writeIn)
    }
}

// MARK: - Which keys dictation may use

enum DictationKeys {
    static let fn = Shortcut(keyCode: kVK_Function, modifiers: 0)
    static let preferred: [Shortcut] = [
        fn,
        Shortcut(keyCode: kVK_RightCommand, modifiers: 0),
        Shortcut(keyCode: kVK_RightControl, modifiers: 0),
        Shortcut(keyCode: kVK_RightOption, modifiers: 0),
    ]

    static func fallback(avoiding talk: Shortcut) -> Shortcut {
        preferred.first { $0 != talk } ?? preferred[0]
    }

    static func refusal(_ key: Shortcut, talk: Shortcut) -> String? {
        if key == talk { return "\(key.display) is your talk key. Pick another key for dictation." }
        if key.keyCode == kVK_Escape { return "Pick another key: esc stops dictation." }
        return key.typingProblem
    }

    static func talkRefusal(_ talk: Shortcut, dictation: Shortcut, dictationOn: Bool) -> String? {
        guard dictationOn, talk == dictation else { return nil }
        return "\(talk.display) is your dictation key. Pick another key to speak, or change the dictation key first."
    }
}

// MARK: - One press of the dictation key

struct DictationPress {
    enum Step: Equatable { case open, ignore, finish, quietCancel, cancel }

    static let shortest = 0.5
    static let longest = 300.0

    private(set) var heldSince: Date?
    private(set) var writing = false

    var holding: Bool { heldSince != nil }
    var busy: Bool { holding || writing }

    mutating func down(at now: Date, enabled: Bool, talking: Bool) -> Step {
        guard enabled, !talking, !busy else { return .ignore }
        heldSince = now
        return .open
    }

    mutating func up(at now: Date) -> Step {
        guard let since = heldSince else { return .ignore }
        heldSince = nil
        if now.timeIntervalSince(since) < Self.shortest { return .quietCancel }
        writing = true
        return .finish
    }

    mutating func escape() -> Step {
        guard holding else { return .ignore }
        heldSince = nil
        return .cancel
    }

    func tooLong(at now: Date) -> Bool {
        guard let since = heldSince else { return false }
        return now.timeIntervalSince(since) >= Self.longest
    }

    mutating func markWriting() { writing = true }

    mutating func written() { writing = false }
}

// MARK: - macOS names and settings dictation depends on

enum PermissionPane {
    static func accessibility(major: Int, minor: Int) -> String {
        if major > 27 || (major == 27 && minor >= 3) { return "System & App Protection Override" }
        if major == 27 { return "Device Control and Data Access" }
        return "Accessibility"
    }

    static var accessibility: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return accessibility(major: v.majorVersion, minor: v.minorVersion)
    }
}

enum FnKey {
    static func hasSystemAction(_ usage: Int?) -> Bool { usage != 0 }

    static var hasSystemAction: Bool {
        hasSystemAction(CFPreferencesCopyAppValue("AppleFnUsageType" as CFString, "com.apple.HIToolbox" as CFString) as? Int)
    }

    @MainActor static func openKeyboardSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") { NSWorkspace.shared.open(url) }
    }
}

enum DictationMicChoice {
    static func pick(chosen: OutputDevice?, inputs: [OutputDevice], builtIn: (OutputDevice) -> Bool,
                     virtual: (OutputDevice) -> Bool = { _ in false }) -> OutputDevice? {
        if let chosen, !chosen.isVirtualMic { return chosen }
        let real = inputs.filter { !$0.isVirtualMic && !virtual($0) }
        return real.first(where: builtIn) ?? real.first
    }
}

// MARK: - The hint for a tap instead of a hold, at most twice a day

enum TapHint {
    static let perDay = 2

    static func due(shown: Int, on day: String?, today: String) -> Bool { day != today || shown < perDay }

    @MainActor static func take(_ defaults: UserDefaults = .standard, now: Date = Date()) -> Bool {
        let today = ISO8601DateFormatter.string(from: now, timeZone: .current, formatOptions: [.withFullDate])
        let day = defaults.string(forKey: "dictationTapHintDay")
        let shown = day == today ? defaults.integer(forKey: "dictationTapHints") : 0
        guard due(shown: shown, on: day, today: today) else { return false }
        defaults.set(today, forKey: "dictationTapHintDay")
        defaults.set(shown + 1, forKey: "dictationTapHints")
        return true
    }
}

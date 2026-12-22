import Foundation

enum DevBuild {
    static let label: String? = {
        if let stamp = Bundle.main.object(forInfoDictionaryKey: "DevBuildStamp") as? String { return stamp }
        return Bundle.main.bundleIdentifier == nil ? "swift run" : nil
    }()

    static var isDev: Bool { label != nil }

    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""

    static var supportFolder: String { isDev ? Brand.name + " Dev" : Brand.name }

    static var supportURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(supportFolder, isDirectory: true)
    }

    static let channel = Brand.env("DEBUG_CHANNEL").flatMap { $0.isEmpty ? nil : $0 }
    static var debugChannel: String { Brand.label("debug") + (channel.map { "." + $0 } ?? "") }

    static func fileSuffix(_ channel: String?) -> String {
        guard let channel else { return "" }
        let safe = channel.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") ? $0 : "_" }
        return "-" + String(safe)
    }

    static var logFolder: URL { logFolder(override: Brand.env("LOG_DIR"), bundled: Bundle.main.bundleIdentifier != nil) }

    static func logFolder(override: String?, bundled: Bool) -> URL {
        if !bundled, let override, override.hasPrefix("/") { return URL(fileURLWithPath: override, isDirectory: true) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/" + supportFolder, isDirectory: true)
    }

    static let logLimit = 5 << 20

    static let logPath: String = PrivateFiles.rotate(
        logFolder.appendingPathComponent(Brand.name + (isDev ? fileSuffix(channel) : "") + ".log")).path
}

// MARK: - Files only this user can read

enum PrivateFiles {
    @discardableResult
    static func folder(_ url: URL) -> Bool {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            return true
        } catch {
            return false
        }
    }

    static func rotate(_ log: URL, limit: Int = DevBuild.logLimit) -> URL {
        folder(log.deletingLastPathComponent())
        let fm = FileManager.default
        let old = log.deletingPathExtension().appendingPathExtension("old.log")
        if let size = (try? fm.attributesOfItem(atPath: log.path))?[.size] as? Int, size > limit {
            try? fm.removeItem(at: old)
            try? fm.moveItem(at: log, to: old)
        }
        for file in [log, old] where fm.fileExists(atPath: file.path) { chmod(file.path, 0o600) }
        return log
    }

    static func append(_ text: String, to path: String) {
        let fd = open(path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        let data = Data(text.utf8)
        _ = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    }

    @discardableResult
    static func replace(_ url: URL, with data: Data) -> Bool {
        guard folder(url.deletingLastPathComponent()) else { return false }
        let temporary = url.path + ".new-" + UUID().uuidString
        let fd = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        let written = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        close(fd)
        guard written == data.count, rename(temporary, url.path) == 0 else {
            unlink(temporary)
            return false
        }
        return true
    }
}

// MARK: - Settings from the command line

enum LaunchArguments {
    static let systemPrefixes = ["Apple", "NS", "com.apple."]

    static func systemOnly(_ arguments: [String: Any]) -> [String: Any] {
        arguments.filter { key, _ in systemPrefixes.contains { key.hasPrefix($0) } }
    }

    static func dropSettings(_ defaults: UserDefaults = .standard) {
        let all = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        let kept = systemOnly(all)
        guard kept.count < all.count else { return }
        defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(kept, forName: UserDefaults.argumentDomain)
    }
}

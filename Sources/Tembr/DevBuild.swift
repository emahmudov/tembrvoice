import Foundation

enum DevBuild {
    static let label: String? = {
        if let stamp = Bundle.main.object(forInfoDictionaryKey: "DevBuildStamp") as? String { return stamp }
        return Bundle.main.bundleIdentifier == nil ? "swift run" : nil
    }()

    static var isDev: Bool { label != nil }

    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""

    static var supportFolder: String { isDev ? Brand.name + " Dev" : Brand.name }

    static let channel = Brand.env("DEBUG_CHANNEL").flatMap { $0.isEmpty ? nil : $0 }
    static var debugChannel: String { Brand.label("debug") + (channel.map { "." + $0 } ?? "") }

    static var logPath: String {
        isDev ? "/tmp/" + Brand.slug + "-dev-debug" + (channel.map { "-" + $0 } ?? "") + ".log" : releaseLog
    }

    static let logLimit = 5 << 20

    private static let releaseLog: String = {
        let files = FileManager.default
        let dir = files.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/\(Brand.name)")
        try? files.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let log = dir.appendingPathComponent("\(Brand.name).log")
        if let size = (try? files.attributesOfItem(atPath: log.path))?[.size] as? Int, size > logLimit {
            let old = dir.appendingPathComponent("\(Brand.name).old.log")
            try? files.removeItem(at: old)
            try? files.moveItem(at: log, to: old)
        }
        return log.path
    }()
}

import SwiftUI

@MainActor
enum GoogleKey {
    static let page = URL(string: "https://aistudio.google.com/apikey")!
    nonisolated static let changed = Notification.Name(Brand.label("googleKeyChanged"))

    static func read() -> String? {
        if let saved = AIKey.read(LiveInterpreter.service) { return saved }
        return DevBuild.isDev ? ProcessInfo.processInfo.environment["GEMINI_API_KEY"] : nil
    }

    @discardableResult
    static func save(_ key: String) -> Bool {
        guard AIKey.save(key, LiveInterpreter.service) else { return false }
        NotificationCenter.default.post(name: changed, object: nil)
        return true
    }

    static func remove() {
        AIKey.remove(LiveInterpreter.service)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    nonisolated static func looksLikeKey(_ text: String) -> Bool {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.range(of: #"^(AIza[0-9A-Za-z_-]{35}|AQ\.[0-9A-Za-z_.-]{30,})$"#, options: .regularExpression) != nil
    }

    enum Check: String, Equatable {
        case works, rejected, region, offline

        var message: String {
            switch self {
            case .works: "The key works."
            case .rejected: "Google didn't accept this key. Copy it again from Google AI Studio and paste the whole key."
            case .region: "Google doesn't offer its live translation in your country yet."
            case .offline: "Couldn't reach Google to check the key. It is saved, and Tembr will use it once you are online."
            }
        }
    }

    nonisolated static let checkURL = URL(string: "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1")!

    nonisolated static let session = URLSession(configuration: .ephemeral)

    nonisolated static func check(_ key: String, session: URLSession = GoogleKey.session) async -> Check {
        var request = URLRequest(url: checkURL)
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.timeoutInterval = 10
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { return .offline }
        return verdict(status: http.statusCode, body: data)
    }

    nonisolated static func verdict(status: Int, body: Data) -> Check {
        switch status {
        case 200, 429: return .works
        case 400, 401, 403:
            let text = String(decoding: body, as: UTF8.self)
            return text.contains("location is not supported") ? .region : .rejected
        default: return .offline
        }
    }

    static var lastCheck: (check: Check, at: Date)? {
        guard let raw = UserDefaults.standard.string(forKey: "googleKeyCheck"), let check = Check(rawValue: raw),
              let at = UserDefaults.standard.object(forKey: "googleKeyCheckedAt") as? Date else { return nil }
        return (check, at)
    }

    static func remember(_ check: Check) {
        UserDefaults.standard.set(check.rawValue, forKey: "googleKeyCheck")
        UserDefaults.standard.set(Date(), forKey: "googleKeyCheckedAt")
    }

    static func forget() {
        UserDefaults.standard.removeObject(forKey: "googleKeyCheck")
        UserDefaults.standard.removeObject(forKey: "googleKeyCheckedAt")
    }
}

struct GoogleKeyRow: View {
    @ObservedObject var model: AppModel
    @State private var draft = ""

    var body: some View {
        let saved = GoogleKey.read() != nil
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(saved ? "Google key saved" : "Google key").font(.system(size: 13)).foregroundStyle(Palette.ink)
                    Text("Needed for \(liveLanguages.map(\.name).joined(separator: ", ")). What you say goes to Google while you hold \(model.settings.talkKey.display). On its free plan Google may use it.")
                        .font(.system(size: 11)).foregroundStyle(Palette.tertiary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if saved {
                    SoftButton(L("Remove")) {
                        GoogleKey.remove()
                        model.objectWillChange.send()
                    }
                } else {
                    SoftButton(L("Get a key")) { NSWorkspace.shared.open(GoogleKey.page) }
                }
            }
            if !saved {
                HStack(spacing: 8) {
                    SecureField("Paste the key here", text: $draft)
                        .textFieldStyle(.plain).font(.system(size: 13, design: .monospaced))
                        .padding(.horizontal, 12).frame(height: 32)
                        .background(RoundedRectangle(cornerRadius: 9).fill(Color.white))
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Palette.line, lineWidth: 1))
                        .onSubmit(save)
                    SoftButton(L("Save"), dark: true, action: save)
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private func save() {
        let key = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, GoogleKey.save(key) else { return }
        draft = ""
        model.speakFromChanged()
    }
}

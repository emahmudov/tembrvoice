import SwiftUI
import Translation

// MARK: - What stops the subtitles

enum SubtitleIssue: Equatable {
    case sound
    case google(LiveTrouble)
    case mac(String)
    case download(String)
    case model(String, offline: Bool)

    var title: String {
        switch self {
        case .sound: "Tembr can't hear the call"
        case .google(.noKey): "Subtitles need your Google key"
        case .google(.key): "Google didn't accept your key"
        case .google(.region): "Google isn't available here"
        case .google(.quota): "Your Google key reached its limit"
        case .google(.stopped): "Can't reach Google"
        case .mac(let why): why
        case .download(let name): "\(name) isn't on this Mac yet"
        case .model(let name, _): "\(name) isn't ready on this Mac"
        }
    }

    var detail: String {
        switch self {
        case .sound: "Turn on Tembr under Privacy & Security, Screen & System Audio Recording. Then open Tembr again."
        case .google(.noKey): "Paste it in Settings."
        case .google(.key): "Paste a new one in Settings."
        case .google(.region): "Google doesn't offer its live translation in your country."
        case .google(.quota): "Tembr tries again every 30 seconds."
        case .google(.stopped): "Tembr keeps trying. Subtitles continue when the connection is back."
        case .mac: "Google can. Everything this Mac plays then goes to Google with your key."
        case .download: "macOS translates it here after a one-time download."
        case .model(_, let offline): offline ? "macOS couldn't download it. Check the internet connection." : "macOS couldn't prepare the language."
        }
    }

    var fix: String? {
        switch self {
        case .sound: "Open System Settings"
        case .google(.noKey), .google(.key): "Open Settings"
        case .google: nil
        case .mac: "Use Google"
        case .download: "Download"
        case .model: "Try Again"
        }
    }
}

struct MacDownload: Equatable {
    let from: String
    let to: String
}

extension AppModel {
    var theirLanguage: Lang { hearLanguages.first { $0.code == targetCode } ?? hearLanguages[0] }

    var macCannot: String? {
        if Recognition.cloudOnly || Recognition.legacy { return "This needs Apple silicon and macOS 26 or later" }
        if !Recognition.macHears(theirLanguage.locale) { return "This Mac can't hear \(theirLanguage.name)" }
        return macPair == .unsupported ? "This Mac can't translate \(theirLanguage.name) into \(settings.speakFromLang.name)" : nil
    }

    func followTheirLanguage() {
        if settings.sourceMode != .fixed(theirLanguage) { sourceSelection = theirLanguage.locale }
        refreshMacPair()
    }

    func refreshMacPair() {
        let from = theirLanguage.code, to = settings.speakFromLang.code
        Task {
            let pair = await MacTranslation.status(from: from, to: to)
            if from == theirLanguage.code, to == settings.speakFromLang.code, pair != macPair { macPair = pair }
        }
    }

    func setSubtitles(_ on: Bool) {
        if !on {
            subtitleChoice = false
            if listen.isRunning { stop() }
        } else if settings.subtitlesBy == nil {
            subtitleChoice = true
        } else if settings.subtitlesBy == .google || macCannot == nil {
            start(byUser: true)
        }
    }

    func chooseEars(_ ears: SubtitleEars) {
        subtitleChoice = false
        if running { stop() }
        settings.subtitlesBy = ears
        setSubtitles(true)
    }

    func changeEars(_ ears: SubtitleEars) {
        if running { chooseEars(ears) } else { settings.subtitlesBy = ears }
    }

    var subtitleIssue: SubtitleIssue? {
        guard let ears = settings.subtitlesBy else { return nil }
        if systemAudioRefused { return .sound }
        if ears == .google {
            if GoogleKey.read() == nil { return .google(.noKey) }
            return running ? listen.liveTrouble.map(SubtitleIssue.google) : nil
        }
        if let why = macCannot { return .mac(why) }
        if macPair == .downloadable { return .download(theirLanguage.name) }
        guard running, let p = modelProblem else { return nil }
        return .model(p.lang.name, offline: p.cause == .offline)
    }

    func fixTitle(_ issue: SubtitleIssue) -> String? {
        issue == .google(.region) && macCannot == nil ? "Use This Mac" : issue.fix
    }

    func fix(_ issue: SubtitleIssue) {
        switch issue {
        case .sound: openSystemAudioSettings()
        case .google(.region): chooseEars(.mac)
        case .google: openSettings()
        case .mac: chooseEars(.google)
        case .download: macDownload = MacDownload(from: theirLanguage.code, to: settings.speakFromLang.code)
        case .model: retryModel()
        }
    }
}

// MARK: - Who listens

struct EarsChoice: View {
    @ObservedObject var model: AppModel
    let inSettings: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Who should listen to the other side?").font(.system(size: 13, weight: .semibold))
            option(.google, icon: "globe", name: "Google", tag: "Recommended",
                   text: "Most accurate, in all \(speakLanguages.count) languages. Everything this Mac plays, the call included, goes to Google with your key. Tell the other side first.")
            option(.mac, icon: "laptopcomputer", name: "This Mac", tag: nil,
                   text: model.macCannot.map { $0 + "." } ?? "Nothing leaves this Mac. Less accurate, in fewer languages.")
            HStack {
                if !inSettings { Text("You can change this in Settings.").font(.system(size: 11.5)).foregroundStyle(.secondary) }
                Spacer()
                Button("Cancel") { model.subtitleChoice = false }.buttonStyle(.borderless).keyboardShortcut(.cancelAction)
            }
        }
    }

    private func option(_ ears: SubtitleEars, icon: String, name: String, tag: String?, text: String) -> some View {
        let able = ears == .google || model.macCannot == nil
        return Button { if able { model.chooseEars(ears) } } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: icon).font(.system(size: 15)).foregroundStyle(able ? Tone.themText : Color.secondary).frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(name).font(.system(size: 13, weight: .semibold)).foregroundStyle(able ? .primary : .secondary)
                        if let tag { Text(tag).font(.system(size: 11)).foregroundStyle(Tone.themText) }
                    }
                    Text(text).font(.system(size: 11.5)).foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(ears == .google ? Tone.them : Color(nsColor: .separatorColor), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .allowsHitTesting(able)
        .accessibilityLabel(able ? "\(name). \(text)" : "\(name), not available. \(text)")
    }
}

struct SubtitleRow: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: AppSettings
    var inSettings = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Subtitles").font(.system(size: 13))
                    if !model.subtitleChoice { SubtitleCaption(model: model, settings: settings) }
                }
                Spacer()
                Toggle("Subtitles", isOn: Binding(get: { model.running || model.subtitleChoice }, set: { model.setSubtitles($0) }))
                    .toggleStyle(.switch).labelsHidden()
            }
            if model.subtitleChoice {
                EarsChoice(model: model, inSettings: inSettings)
            } else if let issue = model.subtitleIssue, let fix = model.fixTitle(issue) {
                Button(fix) { model.fix(issue) }
            }
        }
        .modifier(MacDownloader(model: model))
    }
}

private struct MacDownloader: ViewModifier {
    @ObservedObject var model: AppModel

    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content.translationTask(model.macDownload.map { d in
                .init(source: .init(identifier: MacTranslation.code(d.from)), target: .init(identifier: MacTranslation.code(d.to)))
            }) { session in
                do { try await session.prepareTranslation() } catch { debugLog("translation download: \(error)") }
                await MainActor.run {
                    model.macDownload = nil
                    model.refreshMacPair()
                }
            }
        } else {
            content
        }
    }
}

struct SubtitleCaption: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: AppSettings

    var body: some View {
        if let issue = model.subtitleIssue {
            VStack(alignment: .leading, spacing: 2) {
                Label {
                    Text(issue.title).foregroundStyle(.primary)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tone.alert)
                }
                .font(.system(size: 12.5, weight: .medium))
                note(issue.detail)
            }
        } else if let fetch = model.modelFetch, model.running {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                note("Getting \(fetch.name) ready on this Mac…")
            }
        } else if model.running {
            note("\(settings.subtitlesBy == .google ? "Google" : "This Mac") is listening for \(model.theirLanguage.name)")
        } else {
            note("Show what they say, in \(settings.speakFromLang.name)")
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

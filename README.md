# Tembr

[![Release](https://img.shields.io/github/v/release/emahmudov/tembrvoice?include_prereleases&label=release&color=E8602F)](https://github.com/emahmudov/tembrvoice/releases)
[![Downloads](https://img.shields.io/github/downloads/emahmudov/tembrvoice/total?color=E8602F)](https://github.com/emahmudov/tembrvoice/releases)
[![License](https://img.shields.io/badge/license-Apache_2.0-blue)](LICENSE)
![macOS 14.4+](https://img.shields.io/badge/macOS-14.4%2B-black?logo=apple)
![Swift](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)
![Languages](https://img.shields.io/badge/languages-77-0E8FA6)
[![Last commit](https://img.shields.io/github/last-commit/emahmudov/tembrvoice)](https://github.com/emahmudov/tembrvoice/commits/main)

Speak your own language in any call. Tembr is a macOS menu bar app for calls between people who speak different languages.

<p align="center">
  <img src="docs/images/subtitles.png" alt="The subtitle bar showing the English translation of what the other side said" width="760">
</p>
<p align="center">
  <img src="docs/images/panel.png" alt="The menu bar panel: English and Spanish" width="340">
</p>

Status: beta (0.2.0). Download the app from the Releases page; the beta is not notarized yet, so macOS asks you to allow it once in System Settings › Privacy & Security. What changed in each version is in [CHANGELOG.md](CHANGELOG.md).

- Hold the talk key and speak your own language. The other side of the call hears the translation, spoken in the voice you choose. The app sends it into the meeting app through a virtual microphone (BlackHole 2ch), which it can install for you. Pick BlackHole 2ch as the call's microphone once: while you hold the key, the other side hears the translation instead of your voice, and about a second after the translation ends Tembr passes your own voice through again, so they hear you between translations. Settings › Microphones can turn this off.
- While the other side talks, the app shows live subtitles in your language. Either Google listens (all 77 languages, with your key) or this Mac does (nothing leaves it, fewer languages). A call's text is kept only if you choose a folder for it or turn on meeting recordings; while subtitles run, Tembr keeps it in its own folder in your Library so a crash loses nothing, and removes it when they stop.
- Dictation, off until you turn it on in the panel or in Settings: hold the dictation key (fn unless you pick another), speak any language, let go, and clean text appears at the cursor in whatever app you are in. Google writes it down with your word list as hints. Text fields in most apps get the words directly; web pages and some apps get them through the clipboard, and Tembr puts your own clipboard back once the app has taken the text, if macOS lets Tembr read the clipboard (otherwise the text stays on the clipboard and Tembr says so). If you switch apps before the text arrives, it is copied instead of typed. It can also write the text in another language; on a free Google key that works only up to a daily limit, after which the text comes in the language you spoke until Google resets the limit at midnight Pacific time. While you hold the key the call doesn't hear you. Nothing from dictation is saved; only the last one stays in memory for Paste last dictation.

## Requirements

To run: macOS 14.4 or later. Interpreting, Google's subtitles and dictation need a Google API key, set in the app; subtitles on the Mac itself need Apple silicon and macOS 26.

To build: Xcode 26.4 or later, or the Command Line Tools with the macOS 26.4 or 26.5 SDK (the macOS 27 SDK of the Command Line Tools lacks a SwiftUI macro plugin the build needs).

## Build and test

```sh
scripts/build.sh          # dev build: build/Tembr.app, bundle id com.tembrvoice.mac.dev
scripts/test.sh           # unit tests
python3 scripts/lint.py   # comments, scripts and compiler warnings against scripts/lint-baseline.txt
python3 scripts/strings.py
```

`scripts/live-check.sh` checks dictation against Google with your own recordings: it streams each recorded sentence the way a held key would and prints words wrong per 100, term hits, seconds from release to text, the delay of writing in another language, and whether cleanup keeps the meaning. Each run is also saved under `build/live-checks/`, with its time, commit and settings, so its numbers can be checked later. It reads the Google key from the Keychain item `dictation-google` and the recordings from the folder in `TEMBR_LIVE_DIR`, outside the repo (`scripts/live-check.sh --help` lists the settings); without `TEMBR_LIVE=1` these tests are skipped.

If the Xcode licence is not accepted on the Mac, build against the Command Line Tools SDK, and run `scripts/test.sh` again if the first run after a build reports that the `TestingMacros` plugin was not found:

```sh
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk scripts/build.sh
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk scripts/test.sh
```

`RELEASE=1 scripts/build.sh` makes a release build (bundle id `com.tembrvoice.mac`), and `scripts/package.sh` makes the DMG and zip files.

## Signing

Every build is signed with the hardened runtime and `Resources/Tembr.entitlements`, which asks only for the microphone. macOS ties each permission Tembr gets (Microphone, Screen & System Audio Recording, Accessibility, Input Monitoring) to the app's designated requirement, so the signature decides which apps can use them:

- With `SIGN_IDENTITY` (a Developer ID) the requirement names the Team ID, and `scripts/package.sh` also notarizes the files.
- With a self-signed code-signing identity called `Tembr Local Signing` in the login keychain (or the name in `LOCAL_SIGN_IDENTITY`), the requirement names that certificate: the permissions survive rebuilds, and no other app can take them over.
- Without either, a release build is signed ad hoc and its requirement is its own code hash, so macOS asks for the permissions again after every update. An ad hoc dev build keeps an identifier-only requirement so its permissions survive rebuilds, which means any app signed with the identifier `com.tembrvoice.mac.dev` can use them too. `LOCAL_SIGN_IDENTITY=-` forces an ad hoc build.

To make the local identity once: open Keychain Access, choose Keychain Access › Certificate Assistant › Create a Certificate…, enter the name `Tembr Local Signing`, choose Identity Type Self Signed Root and Certificate Type Code Signing, tick Let me override defaults and set the validity to 3650 days, and keep the other defaults. Then double-click the new certificate, set Trust › Code Signing to Always Trust, and check that `security find-identity -v -p codesigning` lists it. The first build asks whether codesign may use the key: choose Always Allow. macOS keeps a permission with the requirement it saw when you granted it, so after the first build with the identity run `tccutil reset All com.tembrvoice.mac.dev` once and allow the permissions again.

`scripts/package.sh` checks every app with `codesign --verify --strict --deep`, stops if the hardened runtime, the microphone entitlement or a requirement stronger than the identifier is missing, and runs `spctl --assess`, which rejects the app until it is signed with Developer ID and notarized.

## Debug tools

A dev build accepts debug commands on the distributed notification `com.tembrvoice.debug` (`com.tembrvoice.debug.<channel>` when started with `TEMBR_DEBUG_CHANNEL=<channel>`). At every launch it writes a new random token to `~/Library/Application Support/Tembr Dev/debug-token` (`debug-token-<channel>`), a file only your macOS user can read, and it ignores every command that is not signed with that token; its replies are sealed with the token too. Build the client with `swiftc -O tools/lsctl.swift -o tools/lsctl`, then run, for example, `tools/lsctl state`; lsctl reads the token itself, so rebuild it whenever `tools/lsctl.swift` changes. The full list of commands is the `switch` in `AppModel.debugCommand`. The log is `~/Library/Logs/Tembr Dev/Tembr.log` (`Tembr-<channel>.log`), readable only by you and moved to `Tembr.old.log` at launch once it is over 5 MB.

A release build listens only when the hidden `debug` default is on (`defaults write com.tembrvoice.mac debug -bool true`; release builds ignore settings given as launch arguments). It needs the token as well (`tools/lsctl --release state`), answers only the commands that read state (`AppModel.releaseDebugCommands`) and keeps the words of the call out of its replies. Its log, `~/Library/Logs/Tembr/Tembr.log`, holds call text only while the hidden `diagnostics` default is on.

## Security notes

- The Google key is kept in `~/Library/Application Support/Tembr/ai-key-google`, a file only your macOS user can read, left out of Time Machine and sent only to Google, in a request header. Apps that run as you outside the macOS sandbox can still read it, so let the key do as little as possible: on the API Keys page of Google AI Studio, a key marked Unrestricted can be set to Restrict to Gemini API only (in the Google Cloud console this is APIs & Services › Credentials › your key › API restrictions › Generative Language API), and with billing on, set a budget alert in Billing › Budgets & alerts. The key moves to the Keychain once Tembr is signed with Developer ID; until then every new build counts as another app, and the Keychain would ask for your password after each update.
- Every build runs with the hardened runtime, so other apps cannot load their code into Tembr through environment variables or libraries. See Signing for how macOS keeps Tembr's permissions.
- The BlackHole package comes over HTTPS and is checked against its pinned SHA-256, then copied into a folder only root can write and checked there again before `installer` runs it.
- After updating from 0.1.0, quit Tembr (a reset while it runs takes away its microphone and key access in the middle of a session), run `tccutil reset All com.tembrvoice.mac` once, then open the new version and allow the permissions again: 0.1.0 kept them under a requirement that any app with the same identifier could meet. Until the app is signed with Developer ID and notarized, each update may ask for the permissions again; if a permission shows Tembr turned on but does nothing, select Tembr in that list, click −, and allow it again.

## Licence

Apache License 2.0, see `LICENSE` and `NOTICE`.

# Tembr

Tembr is a macOS menu bar app for calls between people who speak different languages.

Status: beta (0.1.0). Download the app from the Releases page; the beta is not notarized yet, so macOS asks you to allow it once in System Settings › Privacy & Security.

- Hold the talk key and speak your own language. The other side of the call hears the translation, spoken in a voice like yours. The app sends it into the meeting app through a virtual microphone (BlackHole 2ch), which it can install for you.
- While the other side talks, the app shows live subtitles in your language. Either Google listens (all 77 languages, with your key) or this Mac does (nothing leaves it, fewer languages). A call's text is kept only if you choose a folder for it or turn on meeting recordings.

## Requirements

To run: macOS 14.4 or later. Interpreting and Google's subtitles need a Google API key, set in the app; subtitles on the Mac itself need Apple silicon and macOS 26.

To build: Xcode 26.4 or later, or the Command Line Tools with the macOS 26.4 or 26.5 SDK (the macOS 27 SDK of the Command Line Tools lacks a SwiftUI macro plugin the build needs).

## Build and test

```sh
scripts/build.sh          # dev build: build/Tembr.app, bundle id com.tembrvoice.mac.dev
scripts/test.sh           # unit tests
python3 scripts/lint.py   # comments, scripts and compiler warnings against scripts/lint-baseline.txt
python3 scripts/strings.py
```

If the Xcode licence is not accepted on the Mac, build against the Command Line Tools SDK, and run `scripts/test.sh` again if the first run after a build reports that the `TestingMacros` plugin was not found:

```sh
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk scripts/build.sh
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk scripts/test.sh
```

`RELEASE=1 scripts/build.sh` makes a release build (bundle id `com.tembrvoice.mac`), and `scripts/package.sh` makes the DMG and zip files.

## Debug tools

A dev build accepts debug commands on the distributed notification `com.tembrvoice.debug`: build the client with `swiftc -O tools/lsctl.swift -o tools/lsctl`, then run, for example, `tools/lsctl state`. The full list of commands is the `switch` in `AppModel.debugCommand`, and the log is `/tmp/tembr-dev-debug.log`.

## Licence

Apache License 2.0, see `LICENSE` and `NOTICE`.

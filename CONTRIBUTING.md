# Contributing

Thank you for helping with Tembr.

## Build and test

You need macOS 14.4 or later to run Tembr, and to build it Xcode 26.4 or later, or the Command Line Tools with a macOS 26 SDK. See the README for the exact commands.

Before you open a pull request, run:

```sh
scripts/test.sh
python3 scripts/lint.py
python3 scripts/strings.py
```

## Code

- Swift, SwiftUI and AppKit only, with no third-party packages.
- Keep changes small and focused, and add a test when you fix a bug.
- Comments are limited to `// MARK:` and `// TODO:`; name things so the code explains itself.
- User-facing text is plain English. Older screens use Chinese localization keys that come from the project Tembr is based on; new code uses English text.

## Privacy

Tembr sends audio only to the service the user chose, with the user's own key. Do not add analytics, tracking or any new network address without saying so in the pull request.

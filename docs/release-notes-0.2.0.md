# Tembr 0.2.0

The second beta of Tembr, a macOS menu bar app for calls between people who speak different languages.

## What's new

- **Choose BlackHole 2ch once for the whole call.** When you are not holding the talk key, Tembr passes your own voice to the call, so the other side hears you between translations. Settings › Microphones can turn this off.
- **Dictation in any app.** Hold the dictation key (fn unless you pick another), speak any language and let go: the text appears where your cursor is. With Write in, you speak one language and get the text in another. Dictation is off until you turn it on.
- **Any talk key**: the left or right ⌥, ⌘ or ⌃, fn, a function key, or a key combination such as ⌃ ⇧ Space.
- **Your choice of voice**: the other side hears a male voice, a female voice, or a voice like yours.
- **English language names** everywhere in the app.
- **Security hardening**: the hardened runtime, a BlackHole install that is checked again just before it runs, debug commands that need a token, and logs only you can read.
- **Fixes**, among them Azerbaijani recognition after a press that was not translated, and a translation that played late after a failed output restart. The full list is in [CHANGELOG.md](https://github.com/emahmudov/tembrvoice/blob/main/CHANGELOG.md).

## Download

| Your Mac | File |
|---|---|
| Apple silicon (M1 or later) | `Tembr-0.2.0-macOS-AppleSilicon.dmg` |
| Intel | `Tembr-0.2.0-macOS-Intel.dmg` |

Not sure which one? Open the Apple menu and choose About This Mac. Open the file, drag Tembr into Applications and open it; the first time, click Open Anyway in System Settings › Privacy & Security.

## Updating from 0.1.0

1. Click the Tembr icon in the menu bar and choose Quit Tembr.
2. Open Terminal, paste `tccutil reset All com.tembrvoice.mac` and press Return. You do this once.
3. Install 0.2.0 as above, replacing the old Tembr in Applications, open it, and allow the microphone, Input Monitoring and the other permissions again when Tembr asks.

Why: 0.1.0 kept its permissions in a way that another app calling itself Tembr could also use, and the reset clears them so that 0.2.0 gets them again under its own signature. Your settings, your Google key and BlackHole 2ch stay as they are.

## Known limits

- Tembr is not notarized by Apple yet. macOS asks you to allow it once in System Settings, and until it is notarized, each new version asks for the permissions again. If a permission shows Tembr turned on but the feature does nothing, select Tembr in that list in System Settings, click −, and allow it again.
- On a free Google key, Write in has a daily limit. Once it is used up, the text comes in the language you spoke until Google resets the limit at midnight Pacific time. A key with billing turned on has a higher limit, and Write in works again within half an hour after you turn billing on.
- On a free key, Google may use your audio to improve its products. For confidential calls, use a key with billing turned on.
- Google's live translation is not offered in every country; it does not work in Russia or Belarus.

## Checksums

SHA-256 of the files, also in `checksums.txt`:

```
51f6e1f10a50a4915ccf09cbc2709b0cbdd018eac3d4f0a9ed9ff7fb50fb3843  Tembr-0.2.0-macOS-AppleSilicon.dmg
9afcc305afbf918ef21c76bdfb35872afb00aa44844b3bd9823a649bdd4fefcf  Tembr-0.2.0-macOS-Intel.dmg
```

To check a download, run `shasum -a 256` on it in Terminal and compare the result with its line above.

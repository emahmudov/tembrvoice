# Changelog

All notable changes to Tembr are listed here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the versions follow [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.2.0] - 2026-12-22

### Added

- Choose any talk key in setup or in Settings › Key: the left or right ⌥, ⌘ or ⌃, fn, a function key, or a key combination such as ⌃ ⇧ Space. A key combination needs no Input Monitoring permission.
- Choose the voice the other side hears: a male voice, a female voice, or a voice like yours. Setup asks once, and Settings can change it later.
- Choose BlackHole 2ch as the call's microphone once for the whole call: when you are not holding the talk key, Tembr passes your own voice to the call, so the other side hears you between translations. For this, Tembr opens your microphone only while a call app uses BlackHole 2ch, leaves recording and transcription apps out, and asks before you quit during a call. Pass my voice to the call in Settings › Microphones turns it off.
- Dictation in any app: hold the dictation key (fn unless you pick another), speak any language, and let go; the text appears where your cursor is. Write in gives you the text in another language. On a free Google key, Write in has a daily limit: after it, the text comes in the language you spoke until Google resets the limit at midnight Pacific time. While you hold the dictation key, the call doesn't hear you. Dictation is off until you turn it on.
- This changelog.

### Changed

- Languages are shown by their English names everywhere, with an English example sentence.
- The beta guides and the README describe the new features, Write in's daily limit, and how to update from 0.1.0.

### Fixed

- Azerbaijani keeps its language hint after a press that was not translated.
- The key combination Tembr suggests is no longer one that macOS already uses.
- Your own voice comes back to the call about a second after the translation ends and holds through the translation's pauses; its delay stays small after stalls, and a microphone at another sample rate than BlackHole 2ch no longer drops or repeats sound. Forwarding retries back off when an output breaks and follow a change of microphone at once.
- A failed output restart drops the queued translation instead of playing it late, and a pause while you hold the key no longer lets the room in before the next part.
- Write in asks Google again when it is slow and stops waiting after 3 seconds. A dictated request such as "translate this into German" is still translated into the language you chose. Once a key's limit is used up, Write in stops asking Google, tries a daily limit again every half hour, forgets the limit when you save a key, and keeps the pause across launches.
- Dictation goes only where you dictated: in Electron apps such as Slack it notices another channel or file, a slow app no longer stalls it, and a read that times out no longer counts as a move. Electron apps get accessibility only when a dictation goes into them.
- A talk key release that the key listener missed no longer blocks dictation.
- When the live dictation reaches a limit, its message says when a daily limit resets instead of "in a minute".

### Security

- Every build runs with the hardened runtime, and release builds no longer use a signature that any app with the same identifier could meet. Updating from 0.1.0 needs one permission reset, described in the guides.
- The BlackHole 2ch package is checked again in a folder only root can write before it is installed, and the password prompt names it.
- Debug commands need a token that changes at every launch, and their replies are sealed. Release builds answer only the commands that read state and ignore settings given as launch arguments.
- Development logs moved from /tmp to ~/Library/Logs/Tembr Dev, readable only by you, and release logs keep the words of a call out.
- Sound test recordings are deleted when the test closes, dictation's clipboard text stays on this Mac, and a text field is no longer read whole.
- The key field saves itself only for text shaped like a Google key, and Settings says how to restrict the key and set a budget alert.
- Release builds keep the older AI services off and no longer ask for local network access.
- The build workflow pins its actions to commit SHAs and has read-only access.

## [0.1.0] - 2026-12-18

### Added

- The first public beta. Hold the right ⌥ key and speak your own language: the other side of the call hears the translation in a voice like yours, in Zoom, Teams, Meet or any call app that lets you choose a microphone, through the BlackHole 2ch virtual microphone that Tembr installs for you.
- Subtitles of what the other side says, in your language, while they speak. Google listens (all 77 languages, with your key) or this Mac does (fewer languages, nothing leaves the Mac).
- Any pair of 77 languages, through Google's live translation with your own key, and a setup window that walks you through languages, the key, the virtual microphone and a sound test.

[0.2.0]: https://github.com/emahmudov/tembrvoice/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/emahmudov/tembrvoice/releases/tag/v0.1.0

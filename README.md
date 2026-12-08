<p align="center">
  <img src="assets/brand/banner.png" alt="Voice Weave: Conversations. Commitments. Action." width="720">
</p>

# Voice Weave

**Conversations. Commitments. Action.**

*Turn conversations into commitments.*

A local-first dictation and meeting assistant for macOS. Flutter UI, native Swift
capture and speech, encrypted local storage. Inspired by Vaani, Wispr Flow and
Granola.

The aim is zero manual steps: it notices a call, asks once to record, transcribes
live, then writes the summary, a title and a list of commitments for you to accept
or reject.

## What it does

- **Dictation:** hold or tap Fn, speak, and the text is pasted at the cursor and
  copied. Vocabulary and spoken corrections ("scratch that") are applied.
- **Meetings:** records system audio and the microphone, transcribes live, and
  stops when the call ends. Transcript lines are labelled You / Them, and optionally
  Speaker N.
- **After a call:** a summary from a template you choose (markdown files you can
  edit), an automatic title, and proposed commitments.
- **Commitments inbox ("Stack"):** one card per meeting. Accept or reject each line
  or the whole meeting, then mark accepted ones Mine or Follow up. Select several and
  open a Copilot CLI session in Terminal with them as context.
- **Floater and menu bar:** a small waveform capsule with Dictate / Record / Open.

## Privacy

- Audio, transcripts and the database stay on your Mac. The database is encrypted
  (SQLCipher) and its key is kept in the macOS Keychain.
- Speech recognition runs locally (Parakeet via Core ML; Whisper is optional).
- Summaries can use a local model (Ollama) or the GitHub Copilot CLI. Copilot sends
  transcript text, not audio, and asks for confirmation first.
- This repository contains no real meeting data. Anything shown in screenshots,
  demos or concept pages must be mock data. Real data lives only in
  `~/Library/Application Support/`, outside the repo and ignored by git.
- No analytics, no accounts. Where your data goes beyond this is up to you.

## Build (macOS, Apple silicon)

Requires Xcode, Flutter and Rust.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
flutter pub get
xcrun xcodebuild -workspace macos/Runner.xcworkspace -scheme Runner \
  -configuration Debug -destination platform=macOS,arch=arm64 \
  -derivedDataPath build/dd -jobs 1 -disableAutomaticPackageResolution build
```

Speech models are not included. Place them under
`~/Library/Application Support/VoiceWeave/models/<model-name>/`. See
`macos/ThirdParty/ModelAttribution.txt` for sources and licenses.

## Status

Debug builds only; release signing and notarization are untested. Working on the
author's Mac: dictation, saved-audio transcription, meeting transcripts, Copilot
and local summaries, the commitments inbox. Not yet verified on a real multi-person
call: the live committed transcript, speaker separation, and the full automatic flow
end to end.

## Brand

<p align="center">
  <img src="assets/brand/brand-board.png" alt="Voice Weave brand identity board" width="640">
</p>

| File | Use |
|---|---|
| `assets/brand/banner.png` | README and social banner: logo, name and tagline |
| `assets/brand/brand-board.png` | Logo lockup with the icon variants (light, dark, gradient, mono) |
| `assets/brand/mark.png`, `mark-flat.svg` | The ribbon mark alone, transparent background; the SVG is a flat vector |
| `assets/brand/icon-white-1024.png` | The app icon: mark on a white tile |
| `assets/brand/icon-dark-1024.png` | Alternate icon: mark on a dark navy tile |
| `assets/brand/icon-mark-1024.png` | The mark at icon size on a transparent background |

The app icon set in `macos/Runner/Assets.xcassets/AppIcon.appiconset/` is generated
from `icon-white-1024.png` at 16, 32, 64, 128, 256, 512 and 1024 px.

## Naming

The product is **Voice Weave**: two words, both capitalized, no hyphen and no
camel-case joining in anything a person reads. Machine identifiers cannot contain
spaces, so they differ on purpose. This is a naming direction only; trademark and
domain availability are not checked.

| Where | Name | Why |
|---|---|---|
| Brand, window title, menus, notifications | `Voice Weave` | Shown to people |
| Tagline | Conversations. Commitments. Action. | Short form. Long form: Turn conversations into commitments. |
| App bundle and executable | `Voice Weave.app` | `PRODUCT_NAME` in `macos/Runner/Configs/AppInfo.xcconfig` |
| GitHub repository and folder | `voice-weave` | Repos cannot contain spaces; hyphen marks the word break |
| Dart package, Rust crate | `voiceweave` | Both require lowercase identifiers; renaming would touch every import |
| Bundle ID | `com.voiceweave.voiceweave` | Reverse-DNS. Keep stable: it keys Keychain, permissions and the data folder |
| Speech worker | `com.voiceweave.voiceweave.SpeechWorker` | Child of the app ID |
| Platform channels | `voiceweave/<area>` | e.g. `voiceweave/calendar`, `voiceweave/meetingdetect` |
| User data | `~/Library/Application Support/com.voiceweave.voiceweave/` | Derived from the bundle ID |
| Models and settings | `~/Library/Application Support/VoiceWeave/` | Existing path, kept so current data keeps working |
| UI concept | `Stack` (`lib/ui_stack/`) | The commitments inbox layout |

## Layout

- `lib/core_app/`: services the UI binds to (no widgets)
- `lib/ui_stack/`, `lib/ui_kit/`: the interface
- `lib/features/`: capture, transcription, summaries, commitments, vocabulary
- `lib/storage/`: encrypted meeting store
- `macos/Runner/`, `macos/SpeechWorker/`: native capture, detection, floater and the
  sandboxed speech worker
- `macos/ThirdParty/`: vendored FluidAudio, WhisperKit, SQLCipher with licenses

## License

MIT. Third-party components keep their own licenses.

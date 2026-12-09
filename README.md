<p align="center">
  <img src="assets/brand/banner.png" alt="Voice Weave: Conversations. Commitments. Action." width="720">
</p>

<p align="center">
  <b>Local-first meeting notes, dictation and commitment tracking for macOS.</b><br>
  Turn conversations into commitments, without a bot in the call and without your audio leaving your Mac.
</p>

<p align="center">
  <img alt="Platform" src="https://img.shields.io/badge/platform-macOS%20(Apple%20silicon)-1F5F64">
  <img alt="Built with" src="https://img.shields.io/badge/built%20with-Flutter%20%2B%20Swift-0B5CF0">
  <img alt="Privacy" src="https://img.shields.io/badge/privacy-local--first-12D9C0">
  <img alt="License" src="https://img.shields.io/badge/license-MIT-lightgrey">
  <img alt="Version" src="https://img.shields.io/badge/version-2.0-1F5F64">
</p>

# Voice Weave

**Conversations. Commitments. Action.**

Most meeting tools stop at a transcript. The useful part is what people agreed to do, and that is the part that gets lost. Voice Weave records the call from your Mac, transcribes it on the device, writes the summary, and hands you a short list of proposed commitments to accept or reject. It also gives you push-to-talk dictation in any app.

<p align="center">
  <img src="assets/screenshots/inbox.png" alt="The commitments inbox: one card per meeting, with a tick or a cross for each proposed commitment" width="900">
</p>

## Why Voice Weave

- **It decides less, so you decide less.** One prompt when a call starts. After that, transcript, summary, title and commitments happen on their own.
- **Commitments, not just notes.** Every call ends with a short inbox of "who will do what", each line tied to the quote it came from.
- **Private by design.** Audio, transcripts and the database stay on your Mac. There is no cloud account and no bot joins your call.
- **Works where you already are.** Dictation pastes at your cursor in any app. Meetings are captured from system audio, so Zoom, Teams, Meet or a browser tab all work.
- **Yours to shape.** Summary templates are plain markdown files. Vocabulary and spoken corrections teach it your names and terms.

## What is new in 2.0

- **A redesigned app.** An icon rail, a top bar with search (⌘K), and one page per job: Inbox, Meetings, Dictation, Vocabulary, Prepare and Settings.
- **A processing queue.** Recordings are transcribed one at a time, in order, and nothing is dropped when your Mac is busy. Work that hits memory pressure waits and retries by itself. Anything that fails shows which step stopped and can be retried from that step.
- **Dictation history you can use.** Every dictation is shown cleaned up (fillers out, your vocabulary applied), with the original one click away, search, and a Failed tab.
- **Per-app call rules.** Choose Ask, Always record or Never for Zoom, Teams, Slack huddles, Google Meet, FaceTime, Webex and Discord. Open Voice Weave at login so no call is missed.
- **Choices on the floating bar.** When a call is detected, the bar offers Record now, Always, Not now, and a menu with Never.
- **A recording-terms agreement.** One clear, one-time agreement that you will get consent from everyone you record. Recording stays off until you agree.
- **Smarter vocabulary.** Names heard several ways (Priya, Pria, Prea) are grouped into one suggestion you confirm.
- **Calendar-aware Prepare.** See the next seven days and write a short brief for any event.
- **Redesigned settings.** Summaries, Speech, Meetings, Permissions, Privacy & data, and Appearance, each on its own page. The old permission status strip is gone; Permissions now lives in Settings.

## Features

### Commitments inbox

One card per meeting. Accept or reject each proposed commitment with a tick or a cross, or decide a whole meeting at once. Accepted items become **Mine** or **Follow up**. Each line shows the quote it came from. Select several and open a GitHub Copilot CLI session with them as context.

<p align="center">
  <img src="assets/screenshots/inbox.png" alt="The commitments inbox: one card per meeting, with a tick or a cross for each proposed commitment" width="900">
</p>

### Call detection and rules

When a meeting app is in a call, Voice Weave asks once on the floating bar: Record now, Always for this app, or Not now. Rules are kept per app in Settings, and recording stops when the call's audio ends.

<p align="center">
  <img src="assets/screenshots/call-prompt.png" alt="Prompt shown when a call is detected: Record this meeting?" width="900">
</p>

<p align="center">
  <img src="assets/screenshots/call-rules.png" alt="Settings, Meetings: open at login and an Ask, Always record or Never rule for each call app" width="900">
</p>

### Dictation anywhere, with a queue

Hold **Fn** to talk, or tap it to start and tap again to stop. The text is cleaned up (fillers, stutters, "scratch that"), pasted where your cursor is, and copied. A small floating bar shows that it is listening.

The Dictation page shows the queue (waiting, working, failed, done) with each recording's steps: Recorded, Transcribed, Cleaned up, Saved. A failed recording keeps its audio and can be retried from the step that stopped. **All dictations** lists everything you have said, newest first, with search.

<p align="center">
  <img src="assets/screenshots/dictation.png" alt="Dictation: hold-to-talk, the processing queue with per-step status, and the latest dictations" width="900">
</p>

<p align="center">
  <img src="assets/screenshots/dictations-all.png" alt="All dictations: search, All, Failed and Today tabs, and Show original on each entry" width="900">
</p>

<p align="center">
  <img src="assets/screenshots/floater.png" alt="The floating bar: a live waveform while dictating, and a one-tap prompt to record a detected call" width="640">
</p>

### Meeting notes you can steer

Every meeting has four tabs: **Commitments**, **Summary**, **Notes** and **Transcript**. Summaries follow a template (general notes, customer call, design review, 1:1, incident review, or your own) with timestamps back into the transcript. Type "shorter, only decisions" under a summary to refine it.

<p align="center">
  <img src="assets/screenshots/meeting-summary.png" alt="A meeting summary with in brief, key points, decisions, action items and open questions" width="900">
</p>

<p align="center">
  <img src="assets/screenshots/meeting-transcript.png" alt="A transcript with timestamps and You and Them labels" width="900">
</p>

### Speakers and live transcript

The microphone and the far end of the call are recorded separately, so lines are labelled **You** and **Them**. An optional diarizer separates individual speakers. The transcript is built while the call is happening, so only the tail is left when you hang up.

### Vocabulary and spoken corrections

Add names and terms, and the tool learns how they are often misheard. Spoken corrections such as "scratch that" or "A, no, B" are applied automatically. Suggestions come from your own meetings, with similar-sounding names grouped.

<p align="center">
  <img src="assets/screenshots/vocabulary.png" alt="Vocabulary: written forms, the ways each is heard, a live try-it box, and suggestions from meetings" width="900">
</p>

### Settings that run once

Pick a summary provider (GitHub Copilot or a local model), a template and a speech model once. Everything after that is automatic.

<p align="center">
  <img src="assets/screenshots/settings-summaries.png" alt="Settings, Summaries: provider cards, template cards and after-meeting options" width="900">
</p>

### Recording terms

Recording and dictation are off until you agree, once, to get consent from everyone you record. Voice Weave cannot verify consent, so the agreement is yours to keep.

<p align="center">
  <img src="assets/screenshots/recording-terms.png" alt="Settings, Privacy and data: the recording terms agreement and what leaves this Mac" width="900">
</p>

> The screenshots are of the running app using invented meetings, people and dictations. No real conversations are shown or stored in this repository.

## How it works

1. **Detect.** A native monitor notices a meeting app playing and capturing call audio, and applies your per-app rule or asks once.
2. **Capture.** System audio and your microphone are recorded as separate tracks into an encrypted store.
3. **Queue and transcribe.** Jobs run one at a time, in order, and are saved to disk. Speech recognition runs on the device (Parakeet through Core ML; Whisper optional) in a sandboxed worker with no network access.
4. **Summarize.** Text, never audio, goes to the GitHub Copilot CLI after a one-time confirmation, or to a local model through Ollama. Citations are checked against the transcript and unsupported claims are dropped.
5. **Propose.** Commitments are extracted with their source quote and land in the inbox for you to accept or reject.

## Privacy

| Data | Where it lives | Leaves your Mac? |
|---|---|---|
| Audio | Encrypted local store | No |
| Transcripts and notes | Encrypted local database (SQLCipher); key in the macOS Keychain | No |
| Speech recognition | On-device model, sandboxed worker without network entitlement | No |
| Summaries | Copilot CLI (text only, after a one-time confirmation) or a local model | Text only, and only if you choose Copilot |

No analytics, no accounts and no telemetry. This repository contains no real meeting data; screenshots use invented examples. Where your own data goes beyond this is up to you.

## Who it is for

- People who spend the day in calls and need the follow-ups to survive them.
- Anyone who dictates a lot and wants it to work in every app.
- Teams and individuals who cannot send meeting audio to a cloud service.

## Status

Version 2.0, tested on one Apple-silicon Mac with debug builds. Working today: dictation with a queue and history, meeting transcripts, Copilot and local summaries, the commitments inbox, call detection with per-app rules, the floating bar, vocabulary suggestions and Prepare.

Not yet verified on real multi-person calls: the live committed transcript, speaker separation, and the full automatic flow end to end. Always-record and Never rules and the notification buttons were not exercised on a live call. Release signing and notarization are untested.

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

## Roadmap

- Release signing and notarization, then a downloadable build
- Verification on real multi-person calls; speaker names
- A stored "cleaned up" step with its own retry
- Vocabulary usage counts and custom shortcuts
- Better commitment wording: owner, action and due date
- Windows

## Contributing

Issues and pull requests are welcome. The aim is to make it work very well for one person first; fixes that help others are gladly accepted. Please keep real meeting data out of issues, screenshots and tests.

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
| UI | `lib/ui_stack/` | The 2.0 interface: rail, top bar and pages |

## Layout

- `lib/core_app/`: services the UI binds to (no widgets)
- `lib/ui_stack/`, `lib/ui_kit/`: the interface
- `lib/features/`: capture, transcription, summaries, commitments, vocabulary, the processing queue (`queue/`) and call rules (`meeting_detection/`)
- `lib/storage/`: encrypted meeting store
- `macos/Runner/`, `macos/SpeechWorker/`: native capture, detection, floater and the
  sandboxed speech worker
- `macos/ThirdParty/`: vendored FluidAudio, WhisperKit, SQLCipher with licenses

## License

MIT. Third-party components keep their own licenses; see `macos/ThirdParty`.

<sub>Keywords: meeting notes, AI notetaker, meeting transcription, action items, dictation, speech to text, local-first, privacy-first, on-device AI, macOS.</sub>

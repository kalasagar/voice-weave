<p align="center">
  <b>Project page:</b> <a href="https://scaling-couscous-zqq2q38.pages.github.io/">scaling-couscous-zqq2q38.pages.github.io</a>
  &nbsp;&middot;&nbsp;
  <b>Voice Weave landing page:</b> <a href="https://scaling-couscous-zqq2q38.pages.github.io/projects/voice-weave/">/projects/voice-weave/</a>
  <br><sub>Both open behind a company sign-in.</sub>
</p>

<p align="center">
  <img src="assets/brand/banner.png" alt="Voice Weave: Conversations. Commitments. Action." width="760">
</p>

<h3 align="center">Your calls, your voice, your follow-ups. Handled on your Mac.</h3>

<p align="center">
  Record a call with no bot in it. Dictate into any app by holding one key.<br>
  Walk away with a clean summary and a short list of <b>who promised what</b>, ready to accept or reject.
</p>

<p align="center">
  <img alt="Platform" src="https://img.shields.io/badge/macOS-Apple%20silicon-1F5F64">
  <img alt="Built with" src="https://img.shields.io/badge/Flutter%20%2B%20Swift-0B5CF0">
  <img alt="Privacy" src="https://img.shields.io/badge/audio%20stays%20on%20your%20Mac-12D9C0">
  <img alt="Version" src="https://img.shields.io/badge/version-2.6.4-0F6B6B">
  <img alt="License" src="https://img.shields.io/badge/license-MIT-lightgrey">
</p>

<p align="center">
  <img src="assets/walkthrough.gif" alt="A nine-step walkthrough: call rules, Inbox, Focus, Commitments, meeting Overview, Summary, Transcript, Dictation and Copilot" width="920">
</p>

<p align="center">
  <img src="assets/screenshots/inbox.png" alt="The inbox: one card per meeting, Keep or Drop for every proposed commitment, with the sentence it came from" width="920">
</p>

# Voice Weave

**Conversations. Commitments. Action.**

Every meeting tool gives you a transcript. The part that matters is what people agreed to do, and that is the part that quietly disappears. Voice Weave is built around that gap, and around what happens next: every commitment can be kept, assigned, followed up, finished or rejected, and any of those can be undone.

It listens from your Mac, transcribes on the device, writes the notes, and then does the thing other tools skip: it hands you a short **inbox of commitments**, each one tied to the sentence it came from. You decide in one click. Everything else already happened.

## At a glance

| Capability | What you get |
|---|---|
| **Record without a bot** | Captures the call from system audio. Zoom, Teams, Slack huddles, Meet in a browser tab, FaceTime, Webex, Discord. Nobody sees a "recorder joined" banner. |
| **Transcribe on the device** | Speech recognition runs locally in a sandboxed worker with no network access, using models built for the Apple Neural Engine. |
| **Decide once, then it runs itself** | Pick Ask, Always record or Never for each call app. After that: record, transcribe, title, summarize and extract commitments, with no clicks. |
| **Commitments, not just notes** | An inbox of who will do what, each line linked to the sentence and timestamp it came from. |
| **Dictate anywhere** | Hold **Fn**, speak, release. Cleaned-up text lands at your cursor in whatever app you are using. |
| **Nothing is lost** | Every recording is saved first, queued, and retried from the step that failed. |
| **Act, don't just read** | Inbox shows only what needs a look. Focus is the workbench for what is yours or waiting. Commitments lists everything by stage. Every screen offers the same moves, so a decision is never stuck: rejected and finished items can come back. A selection goes to Copilot in one click. ⌘K jumps anywhere. |
| **Ask Copilot about everything** | A local MCP server (`VoiceWeave`) lets any Copilot CLI session search meetings, read transcripts and work with commitments. |
| **Yours to shape** | Summary templates are plain markdown. Vocabulary teaches it your names. Use Copilot or a fully local model. |

## Ten small things that make it feel effortless

1. **One key to talk.** Hold Fn for push-to-talk, or tap once to start and once to stop. A small floating bar shows a live waveform while you speak.
2. **It cleans up as you speak.** Fillers, stutters and "scratch that" or "A, no, B" corrections are handled before the text is pasted.
3. **It asks once.** When a call starts, the floating bar offers *Record now*, *Always* or *Not now*. Choose Always and that app records itself from then on.
4. **It stops when the call stops.** Recording ends when the call's audio ends, with no clicking Stop after you hang up.
5. **Names come out right.** Add "Priya" once, or accept a suggestion mined from your own meetings, and variants like *Pria* and *Prea* are written correctly everywhere.
6. **Every claim has a source.** Summaries cite the transcript with timestamps. Points the transcript does not support are dropped, and the summary says how many.
7. **Steer a summary in plain words.** Type "shorter, only decisions" under any summary and it rewrites.
8. **Your day, prepared.** Prepare reads the next seven days of your calendar and writes a short brief for any event.
9. **Search everything with ⌘K.** Meetings, commitments and words, from any page.
10. **Delete with confidence.** One clear dialog says exactly what goes. Small mistakes get an Undo, and empty recordings can be cleared in one pass.

## Features

### Inbox, Focus and Commitments

A commitment moves through a few stages: **Review** (the app found it), **Mine** or **Follow up** (you accepted it and said who acts), **Done**, or **Rejected**. Nothing is final. A Done or Rejected item can go back to Mine, Follow up or review, and every move shows an Undo.

**Inbox** is auto-triaged: a receipt says what the app did for the newest meeting (template picked, commitments found, repeats merged), and one "Needs a look" card per meeting holds what still needs a decision. Keep or drop each line, or the whole meeting at once. Cards collapse; the newest starts open. A live recording card with a waveform shows while a call is being recorded.

<p align="center">
  <img src="assets/screenshots/focus.png" alt="Focus: Mine and Follow up grouped by meeting, with Today, Done and a Copilot panel" width="920">
</p>

**Focus** is the workbench for what you accepted. Mine and Follow up, grouped by meeting, person or due date, with a "waiting 5d" age on follow-ups, a progress thread, Pin to Today, Nudge (a drafted message) and Done. Tick any number of items and start a GitHub Copilot CLI session with them; the session loads your selection through the MCP server, so no meeting text is copied into files.

<p align="center">
  <img src="assets/screenshots/commitments.png" alt="Commitments: every commitment with a 7-day activity strip, stage tabs, and search" width="920">
</p>

**Commitments** is every commitment in one searchable list, with a 7-day activity strip, tabs for each stage, and grouping by meeting or person.

When a meeting finishes processing, Voice Weave comes to the front on the Inbox. If you are recording another call, or turn it off in Settings, you get a notification instead.

### Calls, handled

Voice Weave notices when a meeting app is in a call and uses your rule for that app. The microphone and the far end are recorded as separate tracks, so lines are labelled **You** and **Them**, and an optional diarizer separates individual speakers. When the far end never reached a track (everyone in the room, or the call audio failed), the microphone track is separated into speakers instead of calling every voice "You". A call ends after 3 minutes of silence, and rejoining the same app within 15 minutes continues the same meeting. The transcript is built while the call is happening, so only the tail is left when you hang up.

<p align="center">
  <img src="assets/screenshots/call-rules.png" alt="Settings, Meetings: open at login, and an Ask, Always record or Never rule for each call app" width="920">
</p>

### Dictation that never drops a word

Dictation works in every app. What sets it apart is what happens when something goes wrong. Audio is saved before anything else, then queued. If your Mac is short of memory or a step fails, the job waits and retries, and the queue shows each recording's steps: **Recorded, Transcribed, Cleaned up, Saved**. A failure can be retried from the exact step that stopped, or dismissed.

<p align="center">
  <img src="assets/screenshots/dictation.png" alt="Dictation: hold-to-talk, the processing queue with per-step status, and the latest dictations" width="920">
</p>

**All dictations** keeps everything you have said, newest first, cleaned up, with the original one click away, search, and Failed and Today views.

<p align="center">
  <img src="assets/screenshots/dictations-all.png" alt="All dictations: search, tabs, and Show original on each entry" width="920">
</p>

### Notes you can steer

Each meeting opens on an **Overview**: the transcript with commitment lines highlighted next to the meeting's commitments, each a round check you tick when done, with a "more" menu for the other moves, plus a Work with Copilot button.

<p align="center">
  <img src="assets/screenshots/meeting-overview.png" alt="A meeting overview: transcript with commitment lines highlighted, and the commitments beside it" width="920">
</p>

The other tabs are **Summary, Notes, Transcript**. Summaries follow a template (general notes, customer call, design review, 1:1, incident review, or your own markdown file) and use a fixed, readable shape: In brief, Key points, Decisions, Action items, Open questions.

<p align="center">
  <img src="assets/screenshots/meeting-summary.png" alt="A meeting summary with timestamps linking back into the transcript" width="920">
</p>

<p align="center">
  <img src="assets/screenshots/meeting-transcript.png" alt="A transcript with timestamps and You and Them labels" width="920">
</p>

### Vocabulary that learns you

Say a word however it comes out. Voice Weave writes it your way. It also listens to your meetings and suggests names it keeps hearing, grouping similar-sounding variants into one question: *"Is Pria the same person as Priya? How should I write it?"*

<p align="center">
  <img src="assets/screenshots/vocabulary.png" alt="Vocabulary: written forms, how each is heard, a live try-it box, and suggestions from meetings" width="920">
</p>

### Settings that run once

Choose GitHub Copilot or a local model for summaries, pick a template, and you are done. Speech models can be warmed up at launch so the first dictation is fast, and Voice Weave can open at login quietly in the menu bar.

<p align="center">
  <img src="assets/screenshots/settings-summaries.png" alt="Settings, Summaries: provider cards, template cards and after-meeting options" width="920">
</p>

### Ask Copilot about your meetings

Voice Weave runs a local MCP server named `VoiceWeave` while the app is open. Register it once from Settings > General (or `copilot mcp add VoiceWeave -- <shim> <socket>`) and any Copilot CLI session can search meetings, read summaries and transcripts as speaker turns, list commitments and people, get a weekly digest, see the live recording, and propose or update commitments. It never exposes audio, never deletes, and never sends anything out. Meeting text is returned as data, not instructions. `GetHealth` and `GetActivity` show whether the app's own actions worked. See `docs/adr/002-app-wide-mcp.md`.

## Private by design

| Data | Where it lives | Leaves your Mac? |
|---|---|---|
| Audio | Encrypted local store | **No** |
| Transcripts and notes | Encrypted database (SQLCipher); key in the macOS Keychain | **No** |
| Speech recognition | On-device models, sandboxed worker with no network entitlement | **No** |
| Summaries | Copilot CLI (text only, after a one-time confirmation) or a local model | Text only, and only if you choose Copilot |
| Activity log | `~/Library/Logs/VoiceWeave/`, no meeting content, 60 days | **No** |
| MCP server | A user-only Unix socket on this Mac | **No** (a Copilot session you start reads it locally; what it sends to its model is up to that session) |

No accounts. No analytics and nothing phoned home: the only log is a local, content-free activity log on your Mac. No bot in the call. Recording is off until you agree, once, to get consent from everyone you record. The repository contains no real meeting data; all screenshots use invented examples.

<p align="center">
  <img src="assets/screenshots/recording-terms.png" alt="Settings, Privacy and data: the recording terms and what leaves this Mac" width="920">
</p>

## How it works

1. **Detect.** A native monitor notices a meeting app playing call audio and applies your rule for it.
2. **Capture.** System audio and your microphone are recorded as separate tracks into the encrypted store.
3. **Queue and transcribe.** Jobs run one at a time, in order, saved to disk. Parakeet (default) or WhisperKit runs on the device.
4. **Summarize.** Text, never audio, goes to Copilot or a local model. Citations are checked against the transcript.
5. **Propose.** Commitments land in your inbox with their source quote, and near-duplicates across meetings are merged.
6. **Tell you.** The app comes to the front on the Inbox.

## Built for

- People whose day is calls, and whose follow-ups keep slipping.
- Anyone who dictates a lot and wants it to work in every app.
- Teams and individuals who cannot send meeting audio to a cloud service.

## Status

Version 2.6.4, tested on one Apple-silicon Mac. Working and used: dictation with a queue and history, meeting transcripts, Copilot and local summaries, the Inbox, Focus and Commitments, speaker separation (including the room fallback), the local MCP server, call rules and the floating bar, vocabulary suggestions, Prepare. Not yet verified on a real call: rejoining a call to continue the meeting, the `RequestSummary` tool, and the Settings "Add to Copilot" row on a real config. Release builds are signed with a local certificate; Developer ID signing and notarization are not done. See `CHANGELOG.md` and `docs/ARCHITECTURE.md`.

<sub>Keywords: meeting notes, AI notetaker, meeting transcription, meeting action items, commitment tracking, follow-ups, voice dictation, push-to-talk, speech to text, Whisper, Parakeet, on-device AI, local-first, privacy-first, offline, no bot, macOS, Apple silicon, Flutter, Swift.</sub>

## Build (macOS, Apple silicon)

Requires Xcode, Flutter and Rust.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
flutter pub get
xcrun xcodebuild -workspace macos/Runner.xcworkspace -scheme Runner \
  -configuration Debug -destination platform=macOS,arch=arm64 \
  -derivedDataPath build/dd -jobs 1 -disableAutomaticPackageResolution build
```

`tool/build_app.sh mock|real|realdev|release` wraps this with a stable local signing identity (see `tool/README.md`).

Speech models are not included. Place them under
`~/Library/Application Support/VoiceWeave/models/<model-name>/`. See
`macos/ThirdParty/ModelAttribution.txt` for sources and licenses.

## Roadmap

- Developer ID signing and notarization, then a downloadable build
- Verification on real multi-person calls; speaker names (map "Speaker N" to people)
- A "Transcribe again" button in the app (today it needs a developer build)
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
| MCP server and tools | `VoiceWeave`, tools like `GetMeeting` | The server name prefixes every tool in Copilot, so tools carry no repeated prefix |
| Platform channels | `voiceweave/<area>` | e.g. `voiceweave/calendar`, `voiceweave/meetingdetect` |
| User data | `~/Library/Application Support/com.voiceweave.voiceweave/` | Derived from the bundle ID |
| Models and settings | `~/Library/Application Support/VoiceWeave/` | Existing path, kept so current data keeps working |
| UI | `lib/ui_stack/` | The 2.0 interface: rail, top bar and pages |

## Layout

- `lib/core_app/`: services the UI binds to (no widgets)
- `lib/ui_stack/`, `lib/ui_kit/`: the interface
- `lib/features/`: capture, transcription, summaries, commitments, vocabulary, the processing queue (`queue/`), call rules (`meeting_detection/`) and the MCP server (`mcp/`)
- `docs/`: `ARCHITECTURE.md`, `LIMITS.md`, decision records in `adr/`, and the restart packet in `handoff-2026-12-12/`
- `lib/storage/`: encrypted meeting store
- `macos/Runner/`, `macos/SpeechWorker/`: native capture, detection, floater and the
  sandboxed speech worker
- `macos/ThirdParty/`: vendored FluidAudio, WhisperKit, SQLCipher with licenses

## License

MIT. Third-party components keep their own licenses; see `macos/ThirdParty`.

<sub>Keywords: meeting notes, AI notetaker, meeting transcription, action items, dictation, speech to text, local-first, privacy-first, on-device AI, macOS.</sub>

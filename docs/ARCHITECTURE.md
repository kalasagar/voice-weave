# Voice Weave: architecture

How the app is put together as of 2.6.1. Decisions have their own records in `docs/adr/`; every cap and timeout is in `docs/LIMITS.md`; release notes are in `CHANGELOG.md`. This file is the map.

## What it is
A local-first macOS app (Flutter UI, Swift native layer) that records calls without a bot, transcribes on the device, has Copilot or a local model write the summary, and turns what people promised into an inbox of commitments. A local MCP server lets any Copilot CLI session work with the whole corpus.

## Layers

| Layer | Where | Responsibility |
|---|---|---|
| Interface | `lib/ui_stack/`, `lib/ui_kit/` | Rail, top bar, ⌘K palette, Inbox, Focus, All, Meetings, Dictation, Vocabulary, Prepare, Settings. Design tokens in `lib/ui_kit/ds.dart`. |
| App services | `lib/core_app/` | `AppServices` (wiring), `CommitmentsBoard` (all commitments, selection, Copilot launch), `Toaster`, `Telemetry`, developer flags. No widgets. |
| Features | `lib/features/` | `meeting_capture`, `meeting_detection`, `meeting_transcription`, `automation` (the post-meeting pipeline), `intelligence` (summaries, templates, providers), `commitments`, `queue`, `mcp`, `memory`, `personalization`, `preparation`, `calendar`, `menubar`, `permissions`. |
| Storage | `lib/storage/` | SQLCipher database (`meetings.sqlite`), key in the macOS Keychain, audio stored in the same database in chunks. |
| Native | `macos/Runner/`, `macos/SpeechWorker/` | System-audio and microphone capture, call detection, floating bar, notifications, calendar access, and a sandboxed speech worker with no network entitlement. |
| Vendored | `macos/ThirdParty/` | FluidAudio (diarizer), WhisperKit, SQLCipher, with licenses. |
| Helper | `tool/vw_mcp_shim.dart` -> `assets/helpers/vw-mcp-shim` | Stdio bridge from a Copilot session to the app's socket. Rebuilt with `tool/build_shim.sh`. |

## The meeting pipeline
1. **Detect.** The native monitor sees a meeting app playing call audio and applies your Ask, Always or Never rule for that app (`MeetingDetectionBridge.swift`).
2. **Capture.** System audio of that app (a process tap) and the microphone are recorded as two separate tracks into the encrypted store. A call ends after 3 minutes of silence; rejoining the same app within 15 minutes continues the same meeting (`meeting_capture_controller.dart`).
3. **Queue and transcribe.** Jobs run one at a time and are saved to disk (`features/queue`). Parakeet (default) or WhisperKit runs in the speech worker. Audio is read in batches of 32 chunks.
4. **Label speakers.** The microphone track is "You", the far-end track is "Them". With "Tell speakers apart" on, the diarizer splits the far-end track into "Speaker N". When the far-end track carries almost no speech next to a long microphone track (everyone in the room, or the call audio never arrived) the microphone track is separated into speakers instead (`_separateRoomSpeakers`). A failed separation gets one retry. Echo of the far end on the microphone is dropped.
5. **Summarize.** Transcript text, never audio, goes to Copilot (one-time confirmation) or a local model. A template is picked from the transcript unless you chose one. Citations are checked against the transcript.
6. **Extract and merge.** Commitments are proposed with their source quote. Near-duplicates are merged across meetings by token overlap and owner (`commitment_dedupe.dart`); generic owners such as "Speaker" count as no owner.
7. **Tell you.** The app comes to the front on the Inbox (ADR 004). If you are recording another call, or the setting is off, a macOS notification is posted instead.

## Commitments
Statuses: `proposed` (Inbox, "Needs a look"), `open`, `mine`, `followup`, `done`, `dropped`. The board lists commitments through the meetings they came from. Focus groups them by meeting, person or due date and launches Copilot sessions; All is the searchable full list with Put back.

## The MCP server (ADR 002)
The app serves a Unix socket at `~/.voiceweave-mcp/server.sock` (mode 0600) while it runs. The server is named `VoiceWeave` and has 22 tools with short names (`GetMeeting`, `Search`, `GetHealth`, ...). Tool definitions live in one Dart file shared by the app and the shim, so the shim's offline list cannot drift. Read tools cover meetings, summaries, transcripts, search, commitments, people, a digest, the live recording, dictations, templates, vocabulary, the Focus selection, activity and health. Write tools: `ProposeCommitment` (verbatim quote required), `SetCommitmentStatus`, `AddNote`, `RequestSummary`. Meeting text is always returned behind an untrusted-data frame. Registration: Settings > General, or `copilot mcp add VoiceWeave -- <shim> <socket>`. The shim is installed at `~/Library/Application Support/com.voiceweave.voiceweave/VoiceWeave/bin/vw-mcp-shim` by writing a new file and renaming it over the old one (overwriting a signed binary in place makes macOS kill it).

"Work with Copilot" in Focus publishes the selection as `GetSelection` context, writes a `.mcp.json` and a first message into a fresh session folder, and opens Terminal there. No meeting content is written to that folder.

## Telemetry (ADR 003)
Local only, content-free. One JSON line per event in `~/Library/Logs/VoiceWeave/activity-YYYY-MM-DD.jsonl` (mode 0600, 60 days). It records only features not yet proven in use: notifications (permission, post, delivery, response), call detection and capture health (including a silent-track flag), rejoin decisions, speaker separation, `RequestSummary`, Copilot registration and launch, Vaani import, nudges and pins, queue holds, pipeline errors, and bring-to-front. `GetActivity` and `GetHealth` expose it to Copilot. `GetHealth` says "no data yet" for a stage that has never fired.

## Security and privacy
- Audio and transcripts live only in the encrypted database; the key is in the Keychain. Nothing is sent anywhere except summary text to Copilot, and only if chosen.
- The speech worker has no network entitlement.
- The MCP socket is local and user-only. It exposes no audio, no deletion, no outbound sending.
- Recording is off until the user accepts the consent terms once.
- The repository holds no real meeting data. Docs and screenshots use invented examples.

## Build, install and signing
- `tool/build_app.sh mock|real|realdev|release`. All builds are signed with the local self-signed identity `MenuBarLanes Local Signing` (its designated requirement is `identifier + certificate root`, stable across rebuilds, so Keychain and permission grants persist). The identity carries no personal name or employer.
- `mock` uses a throwaway data folder and mock data. `real` is a debug build on the real data. `realdev` is `real` plus the developer harness (file-driven commands, launch-time audit hooks).
- A release build is `flutter build macos --config-only --release --build-name X --build-number N` then `xcodebuild -configuration Release -derivedDataPath /tmp/vw-rel`, installed with `ditto` into `~/Applications` and zipped to `~/personal/voice-weave-release/`.
- Every Flutter or Xcode command needs `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`. A link failure on `FlutterSecureStorageDarwinPlugin` symbols is a known flake: rerun config-only and rebuild.
- A new build can show a Keychain prompt for `com.voiceweave.store`; until you click Always Allow, the app start stalls before the database opens and the MCP socket is not served.
- Developer ID signing and notarization are not done (they need an Apple Developer account in the owner's own name; see `tool/build_app.sh release`).

## Naming
Product `Voice Weave`; bundle id `com.voiceweave.voiceweave` (keys Keychain, permissions and the data folder, keep it stable); MCP server `VoiceWeave`; data folder `~/Library/Application Support/com.voiceweave.voiceweave/VoiceWeave/` (mock builds use `VoiceWeave-mock/`). See the table in `README.md`.

## Known gaps
Not verified on a real call yet: rejoin continuation, `RequestSummary`, the Settings "Add to Copilot" row on a real config, an interactive Focus launch from the installed app. Unexplained: a real call whose far-end audio track was silent (the silent-track flag will record the next occurrence). A failed Vaani import can leave a partial meeting. "Speaker N" labels are not mapped to names. README screenshots predate the 2.3 redesign.

## Documents
`README.md` (product), `CHANGELOG.md` (releases), `docs/LIMITS.md` (every cap, for review), `docs/rfc-local-mcp.md`, `docs/adr/001` to `004` (decisions), `tool/README.md` (build script), `docs/handoff-2026-12-12/` (restart packet).

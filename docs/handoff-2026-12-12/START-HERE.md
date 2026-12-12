# Voice Weave: restart brief (v2)

Supersedes the 7 Dec packet (`handoff-v1-20261207`, kept in the earlier session folder as history). Built 2026-12-12 ~16:50 IST from session `9eb4d08d-8dde-42ec-8fef-e9bc4aa65cd0` (`/Users/spogiri/.copilot/session-state/9eb4d08d-8dde-42ec-8fef-e9bc4aa65cd0`). Repo: `/Users/spogiri/personal/voice-weave`, branch `main`, HEAD `87b8e4a` plus the docs commit that adds this packet, tag `v2.6.1`.
Receiver: a fresh Copilot CLI session in the repo (assumed, not confirmed).
Coverage: see `coverage.md`. This packet comes from the session's own checkpoint summary and from work done and verified in the session; the raw event log was not re-read line by line.

## What we are building
**Voice Weave**: a local-first macOS app (Flutter + Swift) that records calls without a bot, transcribes on the device, has Copilot or a local model write the summary, and turns what people promised into an inbox of commitments. Owner: Kala Sagar Pogiri (personal project, personal GitHub `kalasagar`, repo `kalasagar/voice-weave`, private). The owner works in three hats at once (engineer, product manager, designer); do not assume an ask is engineering.
Selling point: "Vaani remembers your meetings. Voice Weave makes sure you act on them."

## Where we are (2.6.1, installed in `~/Applications`)
- Installed app is **2.6.1**, signed with the local identity `MenuBarLanes Local Signing` (self-signed; no name or employer in it). Release zips are in `~/personal/voice-weave-release/` (2.2.0 to 2.6.1).
- **Built and used:** the redesigned UI (Inbox, Focus, All, meeting Overview, ⌘K palette, collapsible groups), the post-meeting pipeline, dedupe, template auto-pick, the app-wide MCP server `VoiceWeave` (22 tools), local content-free telemetry with `GetActivity` and `GetHealth`, bring-to-front when a meeting is ready, speaker separation including the room fallback.
- **Verified live this session:** MCP read and write tools from real Copilot sessions (clean folder, real data); notification delivered and tapped (with Do Not Disturb off the banner appeared and opened the Inbox); bring-to-front in the mock build; re-transcription of five real calls with speaker separation (two of them changed labels: one went to 4 speakers, one to 6).
- **Written but not exercised:** rejoin continuation, `RequestSummary`, Settings "Add to Copilot" on a real config, an interactive Focus "Start in Copilot" from the installed app, the bring-to-front off path and recording guard.
- **After the last install the app stalled at start** until a Keychain prompt ("com.voiceweave.store") was answered; by 16:39 the socket was being served again. Re-check this after any new build.

## Decisions and corrections that must survive
1. **Never push, open a PR or publish without explicit approval.** 43 local commits are not pushed; tags `v2.3.0` to `v2.6.1` are local only. The page and zip in the owner's separate work toolkit repo (named in the session's notes, not here) still show 2.1.0; updating them needs a new PR and approval.
2. **No employer association in the app, repo, signing or docs.** Keep this file free of it too. Sign with a personal Apple Developer ID later; the owner needs to supply the team ID (`[needs data: Developer ID name and team ID]`). Local signing stays until then.
3. **Design in HTML first, then build once.** Concept E (`~/personal/voice-weave-design/p-simplify/e/`) is the approved UI. Mock data only in repo, docs and screenshots.
4. **MCP is app-wide and always on; no consent gates** on writes or dictations (owner decision, ADR 002). Keep the verbatim-quote check on `ProposeCommitment`. One switch only: "Local MCP server".
5. **Telemetry covers only unproven features** and can be removed per stage once verified (ADR 003). Local only, no content.
6. **Tool names are short PascalCase**, no repeated server prefix (`GetMeeting`). Server name `VoiceWeave`. Argument names stay snake_case.
7. **Bring the app to the front when a meeting is ready**, notification as fallback, one switch (ADR 004). Focus-state reading was removed as useless.
8. **No caps unless documented**: every cap is in `docs/LIMITS.md` for the owner's review.
9. **No tests, frameworks or tooling unless asked** (standing directive D9), except app code in multiproducts. Decide inline.
10. **Stop what you start**: servers, test apps and Copilot sessions started during a task are stopped afterwards (directive D12). Stop by specific PID.
11. **Avoid actions that trigger macOS permission prompts.** Ad-hoc signed test builds looped microphone prompts. Use `tool/build_app.sh`; run only one Voice Weave copy at a time (they share the bundle id, the MCP socket and notification identity).
12. Terse answers, honest gaps, automation over manual steps.

## What is pending
Priority order, each with its source:
1. **Owner decisions:** Developer ID signing (needs team ID); pushing the repo and tags; updating the toolkit page; whether the in-app transcript and `GetTranscript` should read as clean speaker turns (asked, not answered); whether bring-to-front should wait for idle (offered, not requested).
2. **Test on a real call:** rejoin within 15 minutes continues the same meeting; the silent-track flag; end-of-call timer; the live recording card.
3. **Test:** `RequestSummary`; Settings "Add to Copilot" and "Remove"; interactive "Start in Copilot"; bring-to-front off and while recording.
4. **Unexplained:** a real call on 11 Dec whose far-end audio track was silent (the app captured only the microphone). Cause not found. The activity log's `capture.track` event should show it next time.
5. **Known gaps:** a failed Vaani import can leave a partial meeting; "Speaker N" is not mapped to names; the Inbox receipt has no Undo or Change and there are no "Caught" chips while recording (no data source); Focus header and rail overflow in narrow windows; three queued dictation jobs fail with "audio unfinished" (not investigated); Vaani import, cleanup and merge hooks have no button; README screenshots predate the redesign; no in-app "Transcribe again".
6. **Not re-run:** four long real calls (about 50 to 200 minutes) still carry their old speaker labels.

## Safe continuation
1. Read `state.md` (sections 3 to 6), then check reality: `git status`, `git log --oneline | head`, `pgrep -fl "Voice Weave"`, `ls ~/.voiceweave-mcp`, `copilot mcp list`. Do not trust this packet over what you observe.
2. For code work: `export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`, then `tool/build_app.sh mock` and test in the mock (throwaway data, harness commands via `/tmp/vw-cmd.txt`). Use `realdev` only when real data is needed and the owner has agreed to rewrite transcripts.
3. A release build is about 5 to 10 minutes: `flutter build macos --config-only --release --build-name X --build-number N`, then `xcodebuild` Release into `/tmp/vw-rel`, `ditto` to `~/Applications`, zip to the release folder, tag locally. Quit the old app by specific PID first.
Needs the owner's approval: anything pushed or posted, replacing or deleting user data, new permissions, modifying `~/.copilot/mcp-config.json` beyond the existing `VoiceWeave` entry.
Do not repeat: ad-hoc signed test builds; running two copies at once; overwriting the installed shim in place (rename a new file over it); bookmark-based worker access (from v1).

## Read next
`state.md` (register, delivered work, environment, hazards), `coverage.md` (what this packet did and did not read), `resume-prompt.md` (paste into the new session), then `docs/ARCHITECTURE.md`, `docs/LIMITS.md`, `docs/adr/001` to `004`, `CHANGELOG.md`.

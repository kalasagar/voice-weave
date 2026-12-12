# State (observed 2026-12-12 ~16:50 IST; historical once read)

## 1. Goal and scope register

| ID | Request or outcome | Disposition | Evidence | Remaining gap |
|---|---|---|---|---|
| G1 | A product whose point is acting on meetings: commitments, not just notes ("voice to commitments") | Built | Inbox, Focus, All, MCP, dedupe | Real-call verification of some paths |
| G2 | Simplify the UI to action-driven, keep customization, concept E approved | Done | Concept E mockups; 2.3.0 to 2.6.x built and viewed in the mock app | README screenshots predate it |
| G3 | Automate: record, transcribe, summarize, propose, tell me, no manual steps | Mostly done | Pipeline, template pick, dedupe, bring-to-front | Rejoin and some paths untested on real calls |
| G4 | Remove caps and call splitting; list every cap for review | Done | `docs/LIMITS.md`; 3-minute end gap; 15-minute rejoin window | Owner to review the remaining rows |
| G5 | Local MCP server usable by any Copilot CLI session, short readable names | Done and registered | 22 tools; verified from a clean folder | `RequestSummary`, Settings row untested |
| G6 | Telemetry to see whether actions succeeded or failed, only for unverified features, local only | Done | ADR 003; `GetActivity`, `GetHealth` | Stages with "no data yet" need real use |
| G7 | Notification flow works and the app takes focus directly | Done | Banner tapped, Inbox opened; `focus.bring_to_front` ok in mock | Off path untested |
| G8 | Correct speaker labels on real calls (a real team call showed everyone as "You") | Fixed for the cases tested | Room fallback; five real calls re-run; one went to 4 speakers, one to 6 | Long calls not re-run; cause of the silent far-end track unknown |
| G9 | Sign with the owner's own name, nothing LinkedIn-related | Partly | Local certificate has no name or employer; tracked files have no LinkedIn mentions | Developer ID needs the owner's team ID |
| G10 | Update docs, then hand off | Done | This packet; `docs/ARCHITECTURE.md`; ADR 004 | |
| G11 | In-app transcript and `GetTranscript` as easily readable speaker turns | **Unresolved**: the owner's answer was a correction ("I mean MCP name and tool names") | | Ask before building |

## 2. Delivered, by release
- **2.2.0** Focus home, local MCP v1 (per session), All page, dedupe, template auto-pick, notification, Vaani import, caps removed.
- **2.3.0 / 2.3.1** Redesign (palette, rail, ⌘K, Inbox, Focus, All, meeting Overview), review fixes, collapsible groups, "Drop all".
- **2.4.0 / 2.4.1** App-wide MCP (ADR 002), Copilot launch through MCP, PascalCase then short names with titles, shim install fix (content compare, rename into place).
- **2.5.0 / 2.5.1** Local telemetry and two MCP tools (ADR 003), notification lifecycle, scope cut to unverified features, dead code and Focus-state read removed.
- **2.6.0** Bring to front when a meeting is ready (ADR 004).
- **2.6.1** Room-speaker separation, diarizer retry and telemetry, database open errors name their cause, `realdev` build mode.

## 3. Environment (observed)
- Repo `/Users/spogiri/personal/voice-weave`, branch `main`, remote `origin` = `kalasagar/voice-weave` (private). 43 commits ahead of `origin/main`; tags `v2.3.0` to `v2.6.1` local.
- Installed: `~/Applications/Voice Weave.app` 2.6.1. Zips: `~/personal/voice-weave-release/Voice-Weave-<version>.zip`.
- Data: `~/Library/Application Support/com.voiceweave.voiceweave/VoiceWeave/` (real). Mock: `.../VoiceWeave-mock/`. Logs: `~/Library/Logs/VoiceWeave/` (`activity-*.jsonl`, `mcp.log`). MCP sockets: `~/.voiceweave-mcp/` (`server.sock`, alias `current.sock`). Installed shim: `.../VoiceWeave/bin/vw-mcp-shim`.
- Copilot config: `~/.copilot/mcp-config.json` has a `VoiceWeave` entry (added by this session with `copilot mcp add`; remove with `copilot mcp remove VoiceWeave`).
- Design work: `~/personal/voice-weave-design/` (concept generators and renders; concept E is `p-simplify/e/`). Toolkit clone `/tmp/stk/spogiri-toolkit` is temporary and may be gone.
- Temporary build products in `/tmp/vw-rel`, `/tmp/vw-dd-mock`, `/tmp/vw-dd-realdev` (safe to delete; rebuilt on demand).
- Data changes this session on the real data folder: older Vaani meetings removed (the owner wants none older than 7 days) and 88 recent ones imported with audio; summaries and commitments generated for recent ones; **five real calls re-transcribed** (new transcript revisions; two changed speaker labels, three came out as a single far-end speaker). Summaries, notes and commitments of those calls were not touched, but commitment line references may now point at shifted lines (quotes still match). A real-data debug build was used for the re-transcription and has been stopped.

## 4. Verification this session (and what it does not prove)
| Claim | How checked | Does not establish |
|---|---|---|
| MCP tools work | Real Copilot sessions called status, list, search, digest, transcript, set-status (and back), add-note, a rejected propose | `RequestSummary`; dictation tools |
| Registered server works anywhere | Clean-folder Copilot call returned the right meeting count on the installed app | Behaviour after a new build before the Keychain prompt is answered |
| Notification works | Log chain: request ok, delivered, response, inbox opened | The Review button itself (the banner body was tapped) |
| Bring to front | Mock build, Finder frontmost: app came forward on Inbox; log ok | The installed 2.6.1 app; off path; recording guard |
| Speaker separation | Re-ran five real calls; counted words per speaker via `GetTranscript` | Accuracy of who-is-who; calls over about 50 minutes |
| Build and install | `defaults read` shows 2.6.1; Copilot reports app_version | Developer ID signing |

## 5. Hazards
- **Two copies of the app at once** share the MCP socket, the bundle id and notifications; always stop one first, by specific PID (`pkill` and `killall` are not allowed).
- **A new build stalls at start** behind a Keychain prompt until Always Allow is clicked; the log then shows only `app.start`.
- **Overwriting a signed binary in place** gets it killed (signal 9). The shim installer renames a fresh file over the old one; do the same by hand.
- **Do Not Disturb** holds banners back; it was on from 9 Nov to 12 Dec 14:30 (set through Control Center, not by the app).
- **Real-data debug builds** rewrite transcripts when asked; use the mock for anything that does not need real audio.
- The `rm`-style commands that delete data are consent-gated; `tool/build_app.sh` never launches the app.
- The environment blocks `nc`; use the shim for socket tests (`/tmp/mcpcall.py` may be gone; it was a 15-line JSON-RPC caller).

## 6. Open work with first steps
1. Ask the owner for the Developer ID name and team ID, then follow `tool/build_app.sh release` (codesign with hardened runtime, notarize, staple).
2. Ask before pushing: `git push origin main --follow-tags` (43 commits). Then the toolkit PR for the page and zip.
3. On the next real multi-person call: check `GetHealth` for capture, rejoin and notification stages; check the speaker labels afterwards.
4. Add a "Transcribe again" action in the meeting header if the owner wants to repair old meetings without a developer build (needs wiring the transcription controller into `AppServices`).
5. Investigate the three failing queued dictation jobs ("audio unfinished or unavailable").
6. Refresh the README screenshots from the mock app after the owner confirms the UI.

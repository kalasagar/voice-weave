# Source coverage and reconciliation

## Evidence boundary
Source session: `9eb4d08d-8dde-42ec-8fef-e9bc4aa65cd0` (`/Users/spogiri/.copilot/session-state/9eb4d08d-8dde-42ec-8fef-e9bc4aa65cd0`). Cutoff: 2026-12-12 ~16:50 IST, the turn that asked for docs and this handoff.
Packet built from: (1) the session's compaction summary, which covered the work from the 2.1.0 publishing step through the 2.4.x MCP work; (2) the full detail of the turns after that summary (telemetry, notification test, cleanup, bring-to-front, signing check, speaker-separation investigation, release 2.6.1), which were in working context; (3) fresh observations made while writing this packet (repo state, tags, docs, MCP registration, installed app and socket).
Not read: `events.jsonl` was not re-read line by line, so there is no event-line cutoff or checksum. The 119 operator messages summarised away before the compaction were not re-read; their outcomes are known through the summary only. Checkpoints in the session folder were not re-opened.
Raw history: available locally in the session folder; not copied here.

## What was confirmed fresh at build time
| Item | Observation |
|---|---|
| Repo | `main`, HEAD `87b8e4a` before the docs commit, 43 commits ahead of `origin/main`, tags up to `v2.6.1` |
| Installed app | `~/Applications/Voice Weave.app` 2.6.1, running; `server.sock` present with a 16:39 time |
| Copilot config | `VoiceWeave` present in `~/.copilot/mcp-config.json` |
| Release folder | zips 2.2.0 to 2.6.1 present |
| Tracked files | no mention of LinkedIn outside vendored third-party code |

## Reconciliation of claims
| Earlier claim | Status now |
|---|---|
| "Copilot MCP config blocked by registry policy (403)" | Narrowed: `--additional-mcp-config` is blocked; a workspace `.mcp.json` and a user-level `copilot mcp add` both load |
| Per-session MCP scope and fallback files | Superseded by ADR 002 |
| "No telemetry" in the README | Superseded: a local content-free activity log exists (README updated) |
| "Speaker separation is diarization of the far end only" | Superseded: the microphone is separated too when the far end is nearly empty |
| "Always show Mine and Follow up" and rail-label settings | Removed in the redesign |
| "Silent call audio on 11 Dec cause not found" | Still open; real finding: that call's transcript had one empty far-end line and all speech on the microphone |

## Known gaps in this packet
- Exact wording of the owner's earlier requests is not reproduced; the decisions list in `START-HERE.md` is the distilled form.
- The "who turned Do Not Disturb on" answer comes from the system store (user action via Control Center); no one-to-one attribution to a person beyond that.
- Numbers such as speaker counts and word counts come from `GetTranscript` parsing during the session and were not saved.

# RFC: Local MCP server for Voice Weave (v2, app-wide)

Decision record: `docs/adr/002-app-wide-mcp.md` (supersedes `docs/adr/001-local-mcp.md`).

## Problem
A Copilot CLI session should be able to answer anything about the user's meetings, from any directory, without decrypted copies on disk and without the user pre-attaching material. Starting Copilot from Focus should be a shortcut that points the session at the right material, not a different mechanism.

## Design
```
Copilot CLI --stdio--> vw-mcp-shim <socket> --unix socket--> Voice Weave app --> encrypted store
```
- One socket, `~/.voiceweave-mcp/server.sock` (folder 0700, socket 0600), served from app start. `current.sock` is served as an alias for 2.3.x registrations.
- Registration: Settings > General > Add to Copilot runs `copilot mcp add VoiceWeave -- <shim> <socket>`. Focus also writes a workspace `.mcp.json` for the same socket, which loads even where an extra MCP config is blocked.
- Protocol: MCP over newline-delimited JSON-RPC (`initialize`, `tools/list`, `tools/call`, `ping`). No resources or prompts.
- The shim answers `initialize`, `ping` and `tools/list` itself when the app is closed and returns "Voice Weave is not running." as a tool error for every call. The tool list is one shared Dart file (`lib/features/mcp/mcp_tool_defs.dart`) used by both.
- Answers carry an untrusted-data frame. Lists are JSON with `next_cursor`; transcripts are text with line numbers and `mm:ss`.

## Launch from Focus
Nothing from the meetings is written to disk. The launcher publishes the selection (commitment ids, meetings, which of summary, transcript and notes were ticked) as `VoiceWeaveGetSelection`, writes `.mcp.json` and `prompt.txt`, and opens Terminal. The first message says, in plain words: you have the VoiceWeave MCP tools; call `VoiceWeaveGetSelection` first for the commitments to work on and the material I pointed you at; read details with `VoiceWeaveGetMeeting`, `VoiceWeaveGetSummary` and `VoiceWeaveGetTranscript` only as needed; then follow my request. The selection is context, never a limit.

## Tools
Read:

| Tool | Returns |
|---|---|
| `VoiceWeaveGetStatus` | App version, recording now, counts, newest meeting, summary job state, tool names, what the server cannot do. |
| `VoiceWeaveListMeetings` | Filter by `since`, `until`, `title_contains`, `speaker`, `template`, `status`, `has_open_commitments`; sort; cursor paging. |
| `VoiceWeaveGetMeeting` | Metadata, latest summary, notes, commitments and a transcript outline. |
| `VoiceWeaveGetSummary` | The latest or every summary of a meeting. |
| `VoiceWeaveGetTranscript` | Turns or lines with line numbers and times, from a line, a time or a cursor, optionally one speaker. |
| `VoiceWeaveSearch` | Ranked hits across transcript, summary, notes and commitments. |
| `VoiceWeaveListCommitments`, `VoiceWeaveGetCommitment` | Filter by status, owner, meeting, dates, overdue, text, direction; full detail with sources. |
| `VoiceWeaveListPeople` | Owners with open and waiting counts, oldest waiting age, last meeting. |
| `VoiceWeaveGetDigest` | Day, week or custom rollup: meetings, new, closed and overdue commitments, who the user waits on, meetings needing attention. |
| `VoiceWeaveGetLiveRecording` | Elapsed time and recent live lines while recording. |
| `VoiceWeaveListDictations`, `VoiceWeaveGetDictation` | Dictations. |
| `VoiceWeaveListTemplates`, `VoiceWeaveListVocabulary` | Summary templates; personal vocabulary. |
| `VoiceWeaveGetSelection` | What Focus last pointed a session at. |

Write (always available while the server is on):

| Tool | Effect |
|---|---|
| `VoiceWeaveProposeCommitment` | Adds a `proposed` commitment with a verified verbatim quote; duplicates refused; rate-limited. |
| `VoiceWeaveSetCommitmentStatus` | Sets open, mine, followup, done or dropped; returns the previous status. |
| `VoiceWeaveAddNote` | Appends under a dated "Copilot" heading. |
| `VoiceWeaveRequestSummary` | Queues the app's own summary job. |

Not available, and said so in the tool descriptions: audio, deletion, sending, recording control, status history, source application, a failed-meeting status, semantic search.

## Failure surface
App not running: the shim lists the tools and every call returns "Voice Weave is not running." Server switched off in Settings: calls return an error naming the switch. Every other error says what failed, why and the next action (an unknown id points to the tool that lists ids; a stale cursor says to restart paging; a quote that is not verbatim says to copy it from `VoiceWeaveGetTranscript`).

## Rollout and rollback
The app never edits `~/.copilot/mcp-config.json` itself; Settings runs `copilot mcp add` and `copilot mcp remove`. Rollback: Remove in Settings, or turn off "Local MCP server".

## Open questions
Copilot's per-tool approval behaviour in interactive mode [needs data]. A "connected sessions" list in the app. Whether the CLI uses MCP resources or prompts enough to justify adding them.

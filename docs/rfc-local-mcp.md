# RFC: Local MCP server for Voice Weave

Decision record: `docs/adr/001-local-mcp.md`.

## Problem
Copilot sessions started from Focus need the transcripts, summaries, notes and commitments of the meetings the user attached, from any directory, without decrypted copies on disk.

## Design
```
Copilot CLI --stdio--> vw-mcp-shim <socket> --unix socket--> Voice Weave app --> encrypted store
```
- Per session the app creates `.../VoiceWeave/mcp/<random>/s.sock` (folder 0700, socket 0600). It holds that session's scope: the ticked commitments and, per meeting, which of summary, transcript and notes the user attached.
- The launcher passes `--additional-mcp-config` with a `voiceweave` server (`command: shim, args: [socket]`) and opens Copilot in `$HOME`.
- Protocol: MCP over newline-delimited JSON-RPC (`initialize`, `tools/list`, `tools/call`, `ping`).

## Tools (phase 1, all read-only)
| Tool | Returns |
|---|---|
| `get_selection` | The commitments to work on (text, status, age, quote, meeting) and which files are attached per meeting. Start here. |
| `list_meetings` | Attached meetings with id, title, time and attachment flags. |
| `get_meeting(id)` | Summary and your notes, if attached. |
| `get_transcript(id, from_line?, limit?)` | A chunk (default 200 lines, max 400) of an attached transcript, with `next_from_line`. |
| `search_transcripts(query, limit?)` | Matches inside attached transcripts, with meeting, line and speaker. |
| `list_commitments(meeting_id?)` | Commitments of attached meetings, with source quotes. |

A call for a meeting that is not attached returns a clear refusal telling the user to attach it in the Focus panel ("Add another meeting").

## Failure surface
App not running: the shim still starts, lists the tools, and every call returns the tool error "Voice Weave is not running." No session started: "No meetings are attached. In Voice Weave open Focus, tick commitments, and press Work with Copilot." Session expired: "This session has ended. Start a new one from Focus." Every error names what failed and the next step.

## Rollout and rollback
Per-session config by default (a workspace `.mcp.json`); the app never edits `~/.copilot/mcp-config.json` itself. Optional persistent registration (ADR 001, phase 3): Settings runs `copilot mcp add voiceweave -- <shim> ~/.voiceweave-mcp/current.sock`, and the stable socket serves the current session's scope. Rollback: Remove in Settings (`copilot mcp remove voiceweave`).

## Open questions
Phase 2 writes (`propose_commitment`); Copilot's per-tool approval behaviour in interactive mode [needs data]; a "connected sessions" list in the app.

# ADR 002: App-wide, always-on MCP

Status: accepted by the operator (design and the removal of per-feature gates). Supersedes the scoped model of ADR 001. Decision owner: the operator.

## Context
ADR 001 tied the MCP server to a Copilot session started from Focus: per-session sockets, a scope of ticked commitments and attached meetings, and (from the persistent registration) a "current" scope that followed the last session. That made the server useless for the general case: a Copilot CLI session started anywhere could not ask "what did I commit to this week" or "find where we discussed pricing". Launching Copilot from Focus also shipped the ticked material as plaintext files into the session folder.

## Decision
1. **One server for the whole app.** The app serves a single Unix socket, `~/.voiceweave-mcp/server.sock`, from app start. Any Copilot CLI session reaches it through the bundled stdio shim, registered once (`copilot mcp add VoiceWeave -- <shim> <socket>`, Settings > General) or loaded from the workspace `.mcp.json` that Focus writes. Per-session sockets and the session scope are removed.
2. **The whole local corpus, through 20 tools.** Meetings, summaries, transcripts (as turns or lines), search across transcripts, summaries, notes and commitments, commitments and people, a server-side digest, the live recording, dictations, templates, vocabulary and the Focus selection. Four write tools: `VoiceWeaveProposeCommitment`, `VoiceWeaveSetCommitmentStatus`, `VoiceWeaveAddNote`, `VoiceWeaveRequestSummary`. The tool definitions are one Dart file shared by the app and the shim, so the offline list cannot drift.
3. **Launch loads context through the MCP.** Focus "Work with Copilot" no longer writes `commitments.md`, `summary.md`, `transcript.md` or `notes.md`. It publishes the selection (commitment ids, the meetings and which of summary, transcript and notes the user ticked) as the server's `VoiceWeaveGetSelection` context, writes `.mcp.json` for the stable socket and a first message that tells Copilot to call `VoiceWeaveGetSelection`, then read with `VoiceWeaveGetMeeting`, `VoiceWeaveGetSummary` and `VoiceWeaveGetTranscript` only as needed, then follow the user's prompt. "Files attached" in Focus now means material the session is pointed at. The selection is context only, never a limit. It lives in memory and is gone when the app quits.
4. **One switch.** Settings > General > "Local MCP server" (default on). When off, the socket stays up and every tool call returns an error that says where to turn it on; `tools/list` still works. A listener that refuses everything is equivalent to no listener, and the error is far more useful than the shim's "not running". There is no consent gate on writes or on dictations (operator decision, see below).
5. **Socket naming.** `server.sock` is canonical. `current.sock`, the name 2.3.x registrations point at, is served as an alias so existing registrations keep working. Settings reports such a registration as "older socket name" and offers Update. Stale per-session sockets from 2.3 are swept at start.

## Hats tension (record)
[product/design vs security] Product and design want one always-available assistant surface: the CLI can answer anything about the user's meetings without the user pre-attaching it. Security wants the opposite of what this gives: v1 exposed only what was attached to a session; v2 exposes the user's whole local corpus (including dictations) to any Copilot CLI session on the Mac, and the write tools are available without a per-use switch. Resolution, by the operator: product wins on scope, and the per-feature gates the first design proposed ("Allow Copilot to change commitments", "Include dictations") were dropped. The risk that remains is named, not hidden: meeting text is untrusted input to a model that can call write tools, so an instruction planted in a transcript could try to change a commitment or add a note.

## Mitigations (what holds instead of the gates)
- The socket is a local Unix socket, mode 0600, in a 0700 folder. No TCP, no HTTP, no token to leak. Only processes running as the user can connect.
- Never audio, never deletion, never any outbound send, no control of recording. `VoiceWeaveGetStatus` lists these.
- All meeting-derived text is returned behind an explicit untrusted-data frame.
- Writes can only add or re-label. `VoiceWeaveProposeCommitment` lands as `proposed` in the Inbox for the user to accept, needs a quote that is verified word for word against the transcript (this prevents invented commitments; it is not a gate), refuses duplicates and is rate-limited. `VoiceWeaveSetCommitmentStatus` returns the previous status so it can be undone and never deletes (dropping hides). `VoiceWeaveAddNote` appends under a dated "Copilot" heading and never edits existing notes. `VoiceWeaveRequestSummary` queues the app's own single-flight summary job and reports honestly.
- Every call is logged to `~/Library/Logs/VoiceWeave/mcp.log` with tool, ids, timing and size, never content. This is a debugging aid, not an audit trail: it records what was called, not what it returned.
- The master switch refuses all calls when off.

## Not in this version
- Status history of commitments and the source application of a meeting are not recorded by the app, so those fields and filters are absent, and the tool descriptions say so. A "failed" meeting status is absent for the same reason.
- MCP resources and prompts. Copilot calls tools; resources and prompts would add transport and shim surface for little use. Revisit if a client needs them.
- A notes edit made through `VoiceWeaveAddNote` appears in the app's notes editor on next open; an editor already open will see its normal conflict prompt on save.

## Consequences
The app must be running, otherwise the shim answers the handshake and the tool list and returns "Voice Weave is not running." for each call. Limits and caches are enforced in code and listed in `docs/LIMITS.md`; schema descriptions carry no numeric limits, so changing one never changes the contract. The session folder now holds no meeting content, so there is no plaintext residue to sweep; empty folders older than a day are still removed.

## Supersedes
ADR 001, "Phase 3: persistent registration", and the per-session scope, 5-per-session proposal cap, 12-hour sockets and fallback files described there.

# ADR 001: Local MCP for Copilot sessions

Status: superseded by ADR 002 (app-wide MCP). Kept as the record of the scoped, per-session model. Decision owner: the operator.

Note: the server and tool names below are the pre-2.4.0 ones. From 2.4.0 the server is `VoiceWeave` and tools are PascalCase (`VoiceWeaveGetStatus`, `VoiceWeaveSearch`, ...).


## Context
Copilot sessions started from Focus received a folder of decrypted transcript, summary and notes files. That left plaintext copies outside the encrypted store with no cleanup, froze the context at launch, and tied the session to a folder.

## Options
- **A** Separate stdio server opens the encrypted DB itself. Rejected: the key leaves the app, scoping is advisory, there is no approval path, and it needs a second SQLCipher and schema code path.
- **B** Stdio shim to a Unix socket served by the running app, using the existing store. Chosen.
- **C** App-hosted loopback HTTP with a bearer token. Rejected: largest attack surface (DNS rebinding, any local process), and the token sits in config.
- **E** Keep the folder export and add cleanup. Rejected as the target: plaintext residue (red-team, high severity).

## Decision
B. The app listens on one Unix socket per Copilot session, inside a 0700 folder. The socket path is the unguessable session credential. The app answers MCP calls from the store, and only for what the user attached in the Focus panel (per meeting: summary, transcript, notes). The shim is a small pure-Dart executable bundled as an app asset. The stock macOS netcat is blocked by LinkedIn security policy and is not used.

## Guardrails (from the red-team and operability critics)
Read-only in phase 1. Never audio. Scope is enforced in the app, not by the session. Meeting text is returned inside explicit "untrusted data" framing. Transcript reads are chunked and size-capped. Every call is logged (tool and ids, never content) to `~/Library/Logs/VoiceWeave/mcp.log`. Sockets close on app quit and after 12 hours; stale sockets and old session folders are swept at launch. No plaintext meeting files are written to disk.

## Consequences
The app must be running, so a session shows a clear "Voice Weave is not running" error otherwise. Phase 2 (built): `VoiceWeaveProposeCommitment` needs a line number and a verbatim quote that is checked against the transcript, lands as `proposed` in the Inbox, and is capped at 5 per session. There is no update or delete tool.

Fallback: while Copilot blocks the live tools (registry policy 403), sessions also get a private folder of the attached files, swept after a day. Turn it off once the policy allows the server.

## Phase 3: persistent registration
The user can register Voice Weave once with Copilot (Settings, General, "Local MCP server for Copilot", which runs `copilot mcp add VoiceWeave -- <shim> ~/.voiceweave-mcp/current.sock`), so `copilot mcp list` shows it. The app serves a stable `current.sock` (0600) from app start. Its scope is the current session's: starting a session from Focus replaces it, and the proposal cap resets with it. With no session started, every tool returns "No meetings are attached..." as a tool error. The model stays read-only and scope-enforced in the app, with the same untrusted-data framing, caps and logging. The shim no longer exits when the app is closed: it answers the handshake and tool list and returns "Voice Weave is not running." for each call, and connects once the app is up. The shim lives at a version-independent path under Application Support. The workspace `.mcp.json` per session stays as a fallback. Trade-off: while registered, any Copilot session can read whatever scope is current, so the scope is only as narrow as the last session the user started; Remove undoes it.

## Council record
Draft: design agent (A, B, C). Critics: red-team (B with write tools off), operability (B is the best security for the cost; ranks E > C > B > A on effort), simplicity (E suffices for read-only context; B is the right shape if writes are wanted). The tension between simplicity and privacy was resolved toward privacy, because the folder export is plaintext on disk.

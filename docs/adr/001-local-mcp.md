# ADR 001: Local MCP for Copilot sessions

Status: proposed by the design council, built as phase 1. Decision owner: the operator.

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
The app must be running, so a session shows a clear "Voice Weave is not running" error otherwise. Phase 2 (deferred): `propose_commitment`, landing as `proposed` in the Review stage with a per-session cap. Never an update or delete tool, and never auto-allowed.

## Council record
Draft: design agent (A, B, C). Critics: red-team (B with write tools off), operability (B is the best security for the cost; ranks E > C > B > A on effort), simplicity (E suffices for read-only context; B is the right shape if writes are wanted). The tension between simplicity and privacy was resolved toward privacy, because the folder export is plaintext on disk.

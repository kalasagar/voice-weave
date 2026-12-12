# ADR 003: Local, content-free activity log

Status: proposed by the agent, decided by the operator (design: local only, content-free, no switch). Decision owner: the operator.

## Context
Voice Weave runs a chain with no clicks: detect a call, record, transcribe, summarize, find commitments, notify. When a step did not happen, nobody could tell whether it was skipped, failed, or never started, and an agent asked to help had only meeting data to read. The only trace was `mcp.log`, which covers MCP calls and nothing else. The operator wants an agent to be able to read whether the required actions were taken and whether each worked.

## Scope rule
**Telemetry covers features not yet proven in use. Features verified working are not instrumented, and a stage's instrumentation is removed once the feature is verified.** A verified stage is logged only when it fails (`pipeline.error`), so a regression is still visible. This keeps the log small and every event meaningful, and it means a stage that has never fired reads as "no data yet", never as healthy.

Instrumented now (unverified): the macOS notification lifecycle and the in-app toast; call detection (detected, accepted, dismissed, expired, end-of-call trigger with silence seconds); live capture (started, stopped, interrupted, the rejoin decision with gap seconds and source app, and per-track health: frames, loudest sample, duration, and a silent-track flag for a track that wrote frames but never rose above silence); `RequestSummary`; Settings Add to Copilot and Remove; the Focus "Start in Copilot" launch (including the Terminal open result and a `selection_id` linked to the `GetSelection` call that reads it); Vaani import and cleanup, with the meeting id and stage of a part-way failure; nudge drafts, Today pins and Done; queue holds and failures; app start and quit; and any failure in the post-meeting pipeline.

Not instrumented (verified): MCP read and write tool calls, local transcription and speaker separation, summary generation, template auto-pick, de-duplication, commitment extraction, Inbox keep and drop, Focus rendering and grouping, the All page, the command palette and collapse. The existing `mcp.log` is unchanged and is not duplicated in the activity log. Native events other than notifications and the end-of-call trigger are not logged.

## Decision
1. **A local activity log.** `lib/core_app/telemetry.dart` appends one JSON line per action to `~/Library/Logs/VoiceWeave/activity-YYYY-MM-DD.jsonl` (mode 0600, one file per local day, append only, flushed per event). Recording never throws into the caller and a failed write is dropped. Fields: `ts` (local, with offset), `event`, `outcome` (`ok`, `failed`, `skipped`, `started`), `duration_ms`, `meeting_id`, `counts` (integers), `labels` (choices), `error_code`, a short `error_message`, `app_version`.
2. **Nothing leaves the Mac.** There is no network code, no upload, no third party.
3. **Two read tools.** `GetActivity` (filters, newest first, paged) and `GetHealth` (per in-scope stage: last result, 24 h and 7 d counts, or "no data yet"; recent failures; queue state; recording; memory pressure; and a plain-language attention list). Both are served by the running app through the existing MCP server; the shim lists them offline.
4. **Native notification events are in scope.** The Swift layer reports, through the existing detection channel, the notification permission state, the add result (with the macOS error domain and code), whether the notification is in Notification Center about 2 s later, whether it was presented in the foreground, and what the user did (review, default click, dismiss, record, always, not now) with seconds since delivery. Dart then records whether the Inbox opened. Other native events (capture internals, speech worker) are not logged.
5. **No on/off switch.** Settings shows the folder, a Show in Finder button and the sentence "Stays on this Mac. No meeting content."

## Privacy rules (what is deliberately not recorded)
Never recorded: meeting text, transcript lines, summaries, commitment text, quotes, notes, dictation text, notification titles or bodies, names of people, meeting titles, audio. Allowed: ids, counts, choice labels (template id, provider name, model id, source app name), error code, and an error message that is sanitized (paths under the home folder reduced to a file name, whitespace collapsed, truncated). Messages from framework exceptions are replaced by the type name because some quote the text they failed on. `RequestSummary` refusals record only a code, because tool error text can quote a meeting title. The `meeting_id` is an opaque id.

## Retention
Daily files older than 60 days are deleted at app start. This is listed in `docs/LIMITS.md`.

## What the log can and cannot say
- `skipped` means the app deliberately did not do something or it did not apply (an expired prompt, a queue hold for memory pressure, a notification not found in Notification Center). It is not an error.
- **macOS does not tell an app whether a banner was seen or held back by a Focus.** `notification.delivered` means only that the notification reached Notification Center. The app does not read the Focus state: no public API gives it without a permission prompt, so it is deliberately not collected. When a banner is missing, check Focus or Do Not Disturb in System Settings.
- The floating menu-bar toast cannot report when it fades, so only "shown" is logged for it. The in-app toast records shown and how it ended (closed, timeout, action, replaced).
- The app never removes a delivered notification itself, so `notification.removed` is not emitted. A removal by the user in Notification Center is not observable.
- A process killed or a crash writes no `app.quit`.

## Hats tension (record)
[product vs privacy] Product wants visibility: to know whether the chain worked, and to answer "was the user shown X" without asking them. Privacy wants a record of a meeting tool to say as little as possible. Resolution: log that things happened, never what they were about. The cost is that the log cannot explain a bad summary or show what a notification said; for that an agent must read the meeting through the existing MCP tools, which are gated by the existing switch.

## Consequences
Every instrumented call site adds one synchronous append; events are small and per action, not per audio chunk. The log is plain JSON lines readable by any tool, with the same 0600 mode as the app's other logs. Retention is by file, so a heavy day cannot evict a quiet week.

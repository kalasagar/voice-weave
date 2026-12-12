# Changelog

## 2.6.4

### Fixed
- The "Commitments" label in the side rail was cut off; it now fits.

### Added
- Unit tests for the commitment moves table (`flutter test`).
- README and screenshots now show the Commitments page, the new Focus and meeting overview, and the stages a commitment moves through.

## 2.6.3

### Changed
- One Commitments page replaces All, Mine, Follow up and Rejected.
- In a meeting, each commitment is a round check, the sentence and a "more" menu. The quote lines under commitments are gone from the meeting view and the Commitments page, and the side panel is wider.

## 2.6.2

### Changed
- Every screen offers the same moves for a commitment. Done and Rejected items can go back to Mine, Follow up or review, and any item can be rejected again. Each move shows Undo.

## 2.6.1

### Fixed
- A call where the other side never reached a recorded track (everyone in the room, or the call audio failed) is now separated into speakers on the microphone track too, instead of labelling every voice "You".
- Speaker separation gets a second attempt when it fails, and its outcome is written to the activity log.
- A database that cannot be opened now says why, instead of always blaming the key.

### Changed
- `tool/build_app.sh` has a `realdev` mode: a debug build on the real data folder with developer tools on.

## 2.6.0

### Changed
- When a meeting finishes processing, Voice Weave comes to the front and opens the Inbox instead of relying on a notification. If you are recording another call, or you turn this off (Settings > When a meeting is ready), you get the notification as before.

## 2.5.1

### Removed
- Focus detection in notification telemetry (it read a system file for little value). When a banner is missing, check Focus in System Settings.
- The unused shared commitments rail and the two settings that controlled it.
- The audit and re-transcribe launch hooks now run only in developer builds.

## 2.5.0

### Added
- A local, content-free activity log (`~/Library/Logs/VoiceWeave/activity-YYYY-MM-DD.jsonl`) that records what the app did and whether it worked. It never holds meeting text, names, quotes or audio, never leaves the Mac, and files older than 60 days are deleted at start. Rule: it covers features not yet proven in use. Verified features (MCP read and write calls, local transcription, summaries, template pick, de-duplication, commitment extraction, Inbox keep and drop, Focus rendering) are not logged except when they fail, and a stage's instrumentation can be removed once it is verified. Logged now: notifications and the toast, call detection, live capture (including per-track frames, loudest sample and a silent-track flag, and the rejoin decision), `RequestSummary`, Add to Copilot and Remove, the Copilot launch from Focus linked to the `GetSelection` call that follows it, Vaani import and cleanup, nudge drafts, Today pins and Done, queue holds and failures, app start and quit, and pipeline failures.
- Notification telemetry from the native layer: permission and display settings, whether macOS accepted each notification, whether it reached Notification Center, whether it was presented, and what you did with it. macOS does not say whether a banner was seen, so "delivered" means it reached Notification Center.
- Two MCP tools, `GetActivity` and `GetHealth`, so an agent can read what happened and what needs attention; a stage that never fired reads "no data yet", not healthy. The server now offers 22 tools.
- Settings shows the activity log folder with Show in Finder.
- `docs/adr/003-local-telemetry.md`.

## 2.4.1

### Changed
- The MCP server is named `VoiceWeave` and its tools have short readable names (`GetMeeting`, `ListMeetings`, `Search`, ...); Copilot already shows the server name, so it is not repeated in each tool. Clients that support it show display titles such as "Get Meeting". Re-add the server from Settings, or run `copilot mcp remove voiceweave` and `copilot mcp add VoiceWeave`.

## 2.4.0

### Changed
- The local MCP server is now app-wide and always on. Any Copilot session can ask Voice Weave about your meetings, summaries, transcripts (as turns or lines), commitments, people, dictations and search across all of them, whether or not you started it from Focus. One stable socket replaces the per-session ones; existing registrations keep working.
- Work with Copilot no longer writes meeting files. The session reads through the MCP: Focus tells it which commitments you chose and which summary, transcript and notes you ticked, and it reads the rest as needed. "Files attached" now means material the session is pointed at.
- Copilot can propose commitments (checked against the transcript), change a commitment's status, append a note and ask for a new summary. It cannot read audio, delete anything or send anything. Calls are logged without content in `~/Library/Logs/VoiceWeave/mcp.log`.
- The MCP server is now named `VoiceWeave` and every tool is PascalCase (`GetStatus`, `ListMeetings`, `Search`, ...). Argument and result field names are unchanged. A `voiceweave` entry from earlier builds shows as out of date in Settings; Add to Copilot replaces it.

### Added
- Settings > General > Local MCP server switch (on by default), and a clearer Voice Weave in Copilot row that shows whether the registration is current, older or out of date.
- `docs/adr/002-app-wide-mcp.md`; the RFC and `docs/LIMITS.md` describe the new model and its limits.

### Removed
- The 5-proposal cap and 12-hour life of per-session MCP sessions, and the commitments.md / summary.md / transcript.md / notes.md session files.

## 2.3.1

### Added
- Every meeting and person group in Inbox, Focus and All collapses and expands, with Collapse all / Expand all.
- Voice Weave can be added to Copilot once (Settings > General > Local MCP server for Copilot). It then offers the meetings you attached in your last Work with Copilot session, read-only.

## 2.3.0

### Changed
- New look: warm paper palette with a teal accent, labelled icon rail, and a ⌘K command palette (go to a page, start or stop recording, new note, search).
- Inbox: a live recording card with waveform and live lines, a receipt for the newest processed meeting, "Needs a look" per meeting with Keep, Drop, Keep all and Drop all (undoable), and a "This week" column.
- Focus: group by Meeting, Person or Due; "waiting Nd" age on follow-ups; progress dots; Nudge all per person; a selection bar.
- All commitments: a 7-day activity strip and a Meeting or Person grouping.
- Meeting page opens on an Overview: the transcript with commitment lines highlighted beside the meeting's commitments and summary, plus Work with Copilot for that meeting.
- Copilot sessions now start in their own folder with a workspace `.mcp.json`, so the local MCP server loads even where an extra MCP config is blocked.

### Fixed
- The Inbox recording card no longer breaks while a call is recording, and keeps its elapsed time when you leave and return.
- Done on a selection acts only on the open tab; Enter in the command palette searches instead of running a command.

### Removed
- The "Show page names beside the icons" and "Always show Mine and Follow up" settings, which the new layout makes redundant.

## 2.2.0

### Added
- Focus is the home screen: Mine and Follow up, grouped by meeting or person, any number selectable, with a Copilot panel that attaches the meeting files you choose.
- Local MCP server so Copilot sessions read the meetings you attached (read-only, plus `propose_commitment` with a checked quote, capped at 5 per session).
- All commitments view with search, status filters and Put back for Done and Rejected.
- Near-duplicate commitments are merged across meetings; different named owners stay separate.
- The summary template is chosen from the transcript unless you picked one; new planning, interview, workshop and standup templates.
- A macOS notification with a Review button after each meeting is processed.
- Import from Vaani (last 7 days with audio), a Privacy "Sent so far" counter, and `docs/LIMITS.md` listing every cap.

### Changed
- No cap on transcript segments or on speaker-separation length; audio is read in batches, so long calls transcribe about 13 times faster than real time.
- A call ends after 3 minutes of silence (was 30 seconds); rejoining the same app within 15 minutes continues the same meeting.
- Capture queue and write timeout raised so a slow disk no longer aborts a recording.
- Commitments from every meeting are shown, not just the newest 25.

## 2.1.0

### Changed
- Memory pressure now stops work only at Critical. The WhisperKit 30-second cap and the fixed model allowlist are removed.
- Deleting a meeting is one dialog that lists what goes (recording, transcript lines, commitments), offers audio only or the whole meeting with an option to also delete its commitments, closes itself, confirms with a toast and opens the next meeting.
- Rejecting commitments, removing a vocabulary word and dismissing a failed queue job now show an Undo toast instead of acting silently.

### Added
- Model warm-up at start (Settings > General): a one-second silent job loads the speech model, and a tiny prompt loads a local summary model, so the first dictation is not slow.
- Select mode on Meetings, and an "empty recordings" banner with Review, to delete several meetings at once.
- Delete a single dictation (text and audio) from All dictations.
- Dismiss for failed queue jobs; dismissed recordings are not re-queued at start-up.

### Fixed
- The old delete sheet could stay open, dimmed and empty, after a meeting was deleted.

## 2.0.0

A redesigned app, a processing queue, and clearer privacy.

### Added
- New interface: icon rail, top bar with search (⌘K), and pages for Inbox, Meetings, Dictation, Vocabulary, Prepare and Settings.
- Processing queue for dictation and meeting transcription: one job at a time, in order, saved to disk. Memory-pressure failures wait and retry automatically; other failures show the step that stopped and can be retried from there.
- Dictation page: queue card with per-step status, cleaned-up dictation list, and an All dictations page with search and Failed and Today tabs.
- Per-app call rules (Ask, Always record, Never) for Zoom, Teams, Slack huddles, Google Meet, FaceTime, Webex and Discord, and an Open at login switch.
- Call prompt on the floating bar: Record now, Always, Not now, and a menu with Never. The notification offers Record, Always and Not now.
- Recording terms: a one-time agreement to get consent from everyone you record. Recording and dictation stay off until agreed.
- Vocabulary suggestions that group names heard several ways.
- Prepare: calendar-driven preview of the next seven days with per-event briefs.
- Settings split into Summaries, Speech, Meetings, Permissions, Privacy & data and Appearance.

### Changed
- Dictation text is shown and copied cleaned up (fillers removed, vocabulary applied); the original is kept and one click away.
- Summary tab: template picker, Redo, refine field, and a clearer In brief, Key points, Decisions, Action items, Open questions layout.
- The permission status strip is removed; permissions live in Settings.
- Error messages now say when recording is off because the terms are not agreed.
- Replaced Personal-use mode with the recording terms agreement.

### Fixed
- Fn dictation could stop responding after an error.
- Commitment quotes could attach to the wrong row after a commitment was accepted or rejected.
- Long status text overflowed the dictation card.

### Known gaps
- Always-record and Never rules and the notification buttons are untested on live calls.
- "Cleaned up" is a display step and is not tracked as a separate failure.
- Not verified on real multi-person calls; release signing and notarization are untested.

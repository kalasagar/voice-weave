# Changelog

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

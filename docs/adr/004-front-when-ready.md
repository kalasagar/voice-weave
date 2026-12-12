# ADR 004: Bring the app to the front when a meeting is ready

Status: accepted by the operator. Decision owner: the operator.

## Context
After a meeting is processed, the first design told the user through a macOS notification with a Review button, plus a floating-bar message. That route depends on notification permission and Focus (Do Not Disturb holds the banner back), and it makes the user click twice to reach what they need: the Inbox. The operator asked why the notification route should be needed at all.

## Decision
1. When the automatic post-meeting run finishes, Voice Weave comes to the front and opens the Inbox, on the card for the meeting that just finished.
2. A live recording is never interrupted. If another call is being recorded, or the setting is off, the notification is posted instead. The notification is the fallback, not a second message on top.
3. The behaviour has one switch: Settings > General > "When a meeting is ready" > "Bring Voice Weave to the front" (default on).
4. A manual re-run of a summary does not steal focus; the user is already watching it.

## Trade-off
[product vs interruption] The app can take focus while the user is typing in another window. The operator chose this on purpose and accepted the cost; the switch is the escape. An idle-wait (come forward after a few seconds without input) was offered and not requested. It remains the obvious next step if the behaviour proves too pushy.

## Evidence and limits
Verified in the mock build: with Finder frontmost, the app came to the front on the Inbox when processing finished, and the activity log recorded `focus.bring_to_front` as ok. The off path and the recording guard are in code and not exercised in the installed app. macOS does not tell an app whether a banner was seen or silenced by a Focus mode; the app does not read Focus state (a read of the system store worked only with extra permission and was removed in 2.5.1).

## Consequences
`notification.*` and `focus.bring_to_front` events in the activity log show which route ran. The Inbox receipt ("handled itself") is the first thing the user sees.

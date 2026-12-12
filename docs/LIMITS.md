# Limits and caps in Voice Weave

One place for every cap, timeout and automatic stop. "Status" says what I did this round. Mark any you want changed.

## Fixed this round (they cut real meetings short)

| What | Where | Was | Now | Why it mattered |
|---|---|---|---|---|
| Transcript segments per recording | `macos/SpeechWorker/ParakeetPcmSession.swift` (`buildSegments`) | 500 | none | Speech is cut at every sentence or pause, so a call of roughly 20 to 40 minutes ran out of segments and the rest was silently dropped. This is the "stops after about 30 minutes" symptom. |
| Length of audio for speaker separation | same file (`DiarizerPcmSession`) | 2 hours | none | Longer calls failed speaker separation. Memory use is about 3.8 MB per minute of audio. |
| Estimated-timing segments (fallback) | `macos/SpeechWorker/SpeechWorker.swift` | 200 (50 min) | none | Only used by engines without word timings. |
| Silence before a call counts as over | `macos/Runner/MeetingDetection/MeetingDetectionBridge.swift` (`endGap`, `browserEndGap`) | 30 s, browsers 120 s | 3 min | A quiet half minute (screen share, everyone muted) stopped the recording, and the next sound started a second meeting. This is why one call split into several meetings. Quitting the app and pressing Stop still end it immediately. Rejoining the same app within 15 minutes continues the same meeting instead of starting a new one (`meeting_capture_controller.dart`, `_continueWindow`). |
| Audio queue before a write | `macos/Runner/Audio/PcmChunkPump.swift` | 1 MiB / 128 chunks | 512 MiB / 100 000 | A slow disk write for about two seconds failed the whole capture. |
| Audio write timeout | same file | 30 s | 5 min | A busy database could abort a recording. |
| Commitments shown | `lib/core_app/commitments_board.dart` | newest 25 meetings, 25 per meeting | all | Older meetings' commitments never appeared in Focus or Inbox. |
| Add-another-meeting list, empty-recording check | `focus_page.dart`, `meetings_page.dart` | 15 and 40 meetings | all loaded meetings | |
| Today picks | `focus_pins.dart` | 3 | none | Done earlier. |

## Still in place: your call

| What | Where | Value | My view |
|---|---|---|---|
| Memory pressure | `macos/Runner/CaptureSafety.swift` (`memoryPressureIsNormal`) | Blocks capture and transcription only at Critical; Warning is allowed | Keep. Critical means the Mac is about to kill apps. |
| Meeting age kept in the app | Vaani import and cleanup (`vaani_import_flow.dart`) | 7 days | Your rule. Applies to import and the one-time cleanup, not to new recordings. |
| Capture control calls | `meeting_capture_controller.dart:137-138`, `dictation_controller.dart:58-59` | 35 s to start or stop, 30 s to close storage | Remove or raise if starts fail on a slow disk. |
| Meeting-start prompt | `meeting_detection_controller.dart:178` | Disappears after 90 s | Fine. |
| Copilot summary request | `copilot_model_client.dart:17` | 4 min | Long meetings may need more. |
| Local model request | `local_model_client.dart:224` | 3 min | Same. |
| Processing queue retry | `processing_queue.dart:91` | Retries every 30 s | Fine. |
| Startup recovery of dictations | `main.dart` (`_recoverUnfinishedDictations`) | Last 24 hours, 10 items | Fine. |
| MCP server pagination | `mcp_tools_read.dart` (`pageLimit`) | Default 50 rows per call, at most 200 per call. No limit on how far a client pages with `next_cursor`. Applies to meetings, commitments, people, search hits, transcript rows, dictations and vocabulary. | Per-call size only protects the model's context window. Raise the 200 if you want bigger pages. |
| MCP transcript search | `mcp_tools_read.dart` (`_search`) | Without a meeting id, date range or speaker, the app's fast text index is used and it returns its 100 best matches; the answer says so. With any of those filters, transcripts are read exhaustively. | The index cap is a safety bound on one query. The exhaustive path is slower on a long history. |
| MCP digest | `mcp_tools_read.dart` (`_digest`) | Counts are complete; each list shows 50 rows | Display only. |
| MCP proposed commitments | `mcp_tools_write.dart` | 30 per 10 minutes across all sessions; text up to 300 characters, owner up to 80 | A flood guard for the Inbox, not a cap on the total. A verbatim quote is always required. |
| MCP notes | `mcp_tools_write.dart` | One appended note up to 10 000 characters | Appends only; split longer text across calls. |
| MCP summary jobs | `meeting_autopilot.dart` | One at a time; a second request is refused until the first ends | The app's own summary job is single-flight. |
| MCP read caches | `mcp_data.dart` | Meeting and commitment lists 20 s, per-meeting facts and notes 2 min, one transcript 30 s; cleared by every MCP write | Reads can lag an edit made in the app by up to the cache time. |
| MCP call log | `mcp_host.dart` | `~/Library/Logs/VoiceWeave/mcp.log`, rotated once to `mcp.log.1` at about 5 MB. Tool, ids, timing and size, never content | A debugging aid. |
| Activity log | `lib/core_app/telemetry.dart` | `~/Library/Logs/VoiceWeave/activity-YYYY-MM-DD.jsonl`, one file per day, mode 0600. Files older than 60 days are deleted at app start. Local only, no meeting content, no on/off switch (Settings shows the folder and says so). Only features not yet proven in use are logged (ADR 003). | The retention is yours to change; raise it if you want longer trends. See ADR 003. |
| MCP activity pagination | `mcp_tools_read.dart` (`_activity`, `_health`) | `GetActivity` pages like the other lists: default 50, at most 200 per call, newest first, `next_cursor` for more. `GetHealth` reads the retained log (at most 40 000 events) so that "no data yet" means the stage never fired. | Per-call size protects the model's context window; the health window is a cost bound. |
| MCP socket | `mcp_host.dart` | No expiry. Served from app start while the app runs; the server answers calls only while Settings, "Local MCP server", is on | Replaces the 12-hour session sockets of 2.3. |
| Room-speaker separation | `meeting_transcription_controller.dart` (`_separateRoomSpeakers`) | Runs on the microphone track only when it has at least 60 words and the far-end tracks have fewer than one tenth as many | A call whose far end never reached a track would otherwise label every voice "You". Raise the 10 to be stricter. |
| Speaker separation retry | same file (`_diarize`) | One retry after 8 s, then the track keeps its single label | The separator failed once in a while for no lasting reason. |
| Bring to front | `main.dart` (`_announceReady`) | Not when another call is recording; off with Settings > "When a meeting is ready" | ADR 004. Falls back to the notification. |
| Speech backlog | `ParakeetPcmSession.swift` (`maxBufferedSamples`) | Fails with "fell behind" if audio arrives faster than it is transcribed | Backpressure. Raise it if you see that error. |
| Page sizes | `encrypted_meeting_store.dart` | 25 rows per page; audio batch 1 MiB, 128 chunks | Internal paging; nothing is lost. |
| Single audio chunk | `core/audio.dart:4`, `PcmChunkEncoder.swift:43` | 256 KB | Internal; not a length limit. |
| Vocabulary suggestions, dictation styles shown | `vocabulary_page.dart`, `dictation_page.dart` | 6 and 10 | Display only. |
| Onboarding and recording consent | `CaptureSafety.swift` | Capture and transcription refuse until the recording terms are agreed | Your standing choice. |

## Not limits
Live transcription windows of 30 s, the 0.6 s pause that starts a new segment, and the 30 s maximum span of one segment are how text is chopped, not caps on length.

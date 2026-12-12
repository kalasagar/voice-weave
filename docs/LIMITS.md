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
| Copilot MCP session | `mcp_host.dart` | 12 hours; session folders swept after 1 day | Fine. |
| MCP read tools | `mcp_host.dart` | transcript chunk 400 lines, search 50 hits, 5 proposed commitments per session | Chunking only protects Copilot's context. The proposal cap is a safety limit. |
| Speech backlog | `ParakeetPcmSession.swift` (`maxBufferedSamples`) | Fails with "fell behind" if audio arrives faster than it is transcribed | Backpressure. Raise it if you see that error. |
| Page sizes | `encrypted_meeting_store.dart` | 25 rows per page; audio batch 1 MiB, 128 chunks | Internal paging; nothing is lost. |
| Single audio chunk | `core/audio.dart:4`, `PcmChunkEncoder.swift:43` | 256 KB | Internal; not a length limit. |
| Vocabulary suggestions, dictation styles shown | `vocabulary_page.dart`, `dictation_page.dart` | 6 and 10 | Display only. |
| Onboarding and recording consent | `CaptureSafety.swift` | Capture and transcription refuse until the recording terms are agreed | Your standing choice. |

## Not limits
Live transcription windows of 30 s, the 0.6 s pause that starts a new segment, and the 30 s maximum span of one segment are how text is chopped, not caps on length.

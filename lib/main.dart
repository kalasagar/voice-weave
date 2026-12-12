import 'dart:io';
import 'dart:math';
import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' show AppExitResponse, ImageByteFormat;
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'core/meeting.dart';
import 'core/audio.dart';
import 'dictation/dictation_flow.dart';
import 'features/calendar/eventkit_calendar_source.dart';
import 'features/commitments/commitments_controller.dart';
import 'features/automation/meeting_autopilot.dart';
import 'core_app/toaster.dart';
import 'features/queue/processing_queue.dart';
import 'dictation/saved_audio_transcriber.dart';
import 'features/menubar/menubar_controller.dart';
import 'core_app/debug_seed.dart';
import 'core_app/dev_flags.dart';
import 'features/intelligence/ai_settings.dart';
import 'features/preparation/preparation_controller.dart';
import 'features/personalization/dictation_rendering.dart';
import 'features/personalization/personalization_controller.dart';
import 'features/personalization/vocabulary_apply.dart'
    show vocabularyApplyMaxTerms;
import 'features/meeting_detection/call_apps.dart';
import 'features/meeting_detection/meeting_detection_controller.dart';
import 'features/memory/memory_controller.dart';
import 'features/meeting_capture/meeting_capture_controller.dart';
import 'features/meeting_transcription/meeting_transcription_controller.dart';
import 'presentation/presentation_state.dart';
import 'presentation/voiceweave_shell.dart';
import 'core_app/app_services.dart';
import 'core_app/commitments_board.dart';
import 'core_app/telemetry.dart';

import 'package:path_provider/path_provider.dart';

import 'features/commitments/copilot_session_launcher.dart';
import 'features/mcp/mcp_host.dart';
import 'features/memory/vaani_import_flow.dart';
import 'features/memory/vaani_importer.dart';
import 'core_app/debug_hooks.dart';
import 'ui_stack/stack_app.dart';
import 'storage/encrypted_meeting_store.dart';

void main() {
  LicenseRegistry.addLicense(() async* {
    for (final (name, path) in _nativeLicenses) {
      yield LicenseEntryWithLineBreaks([
        name,
      ], await rootBundle.loadString(path));
    }
  });
  runApp(const MainApp());
}

const _nativeLicenses = <(String, String)>[
  (
    'Speech model and runtime attribution',
    'macos/ThirdParty/ModelAttribution.txt',
  ),
  ('SQLCipher Community', 'macos/ThirdParty/SQLCipher/SQLCIPHER_LICENSE.txt'),
  ('WhisperKit', 'macos/ThirdParty/WhisperKit/LICENSE'),
  ('WhisperKit third-party notices', 'macos/ThirdParty/WhisperKit/NOTICES'),
  ('FluidAudio', 'macos/ThirdParty/FluidAudio/LICENSE'),
  (
    'fastcluster',
    'macos/ThirdParty/FluidAudio/ThirdPartyLicenses/fastcluster-LICENSE.md',
  ),
  (
    'Japanese G2P',
    'macos/ThirdParty/FluidAudio/ThirdPartyLicenses/JapaneseG2P-LICENSE.md',
  ),
  (
    'Kokoro Spanish/French G2P',
    'macos/ThirdParty/FluidAudio/ThirdPartyLicenses/KokoroAneSpanishFrenchG2P-LICENSE.md',
  ),
  (
    'LuxTTS English G2P',
    'macos/ThirdParty/FluidAudio/ThirdPartyLicenses/LuxTtsEnglishG2P-LICENSE.md',
  ),
  (
    'NeMo text processing',
    'macos/ThirdParty/FluidAudio/ThirdPartyLicenses/NemoTextProcessing-LICENSE.md',
  ),
  ('VBx', 'macos/ThirdParty/FluidAudio/ThirdPartyLicenses/vbx-LICENSE.md'),
  (
    'KokoroANE v3',
    'macos/ThirdParty/FluidAudio/ThirdPartyLicenses/KokoroANE-v3/mattmireles-LICENSE',
  ),
  (
    'KokoroANE v3 conversion',
    'macos/ThirdParty/FluidAudio/ThirdPartyLicenses/KokoroANE-v3/conversion-LICENSE',
  ),
  (
    'KokoroANE v3 notices',
    'macos/ThirdParty/FluidAudio/ThirdPartyLicenses/KokoroANE-v3/NOTICE',
  ),
];

/// Feasibility inspection screen for the Mac milestone. Every check below
/// calls into native macOS APIs via [_channel]; nothing here is simulated.
class MainApp extends StatefulWidget {
  const MainApp({super.key});

  @override
  State<MainApp> createState() => _MainAppState();
}

class _MainAppState extends State<MainApp> {
  static const _channel = MethodChannel('voiceweave/feasibility');
  static const _dictationChannel = MethodChannel('voiceweave/dictation');
  final Map<String, Object?> _results = {};
  SemanticsHandle? _semantics;
  bool _running = false;
  bool _transcribing = false;
  bool _showChecks = false;
  bool _showDeveloper = false;
  String? _selectedModel;
  String? _modelError;
  int _modelRequest = 0;
  int _readinessRequest = 0;
  Map<String, bool> _modelFiles = const {};
  String? _sampleTranscript;
  String? _sampleError;
  EncryptedMeetingStore? _store;
  String? _workspaceError;
  bool _openingWorkspace = false;
  bool _workspaceAttempted = false;
  DictationFlow? _dictationFlow;
  DictationFlowState? _dictationState;
  bool _dictationReady = false;
  String _dictationReadiness =
      'Agree to the recording terms in Settings > Privacy & data to enable dictation.';
  bool _changingShortcut = false;
  bool _shortcutMayBeActive = false;
  String? _shortcutMessage;
  String? _copyError;
  bool _personalUse = false;
  bool _personalUseBusy = false;
  MemoryController? _memory;
  MeetingCaptureController? _meetingCapture;
  MeetingTranscriptionController? _meetingTranscription;
  AiSettings? _aiSettings;
  MeetingAutopilot? _autopilot;
  ProcessingQueue? _queue;
  StreamSubscription<String>? _finishedSub;
  MeetingDetectionController? _detection;
  StreamSubscription<DetectedMeeting>? _recordRequestSub;
  StreamSubscription<int>? _endRequestSub;
  StreamSubscription<void>? _reviewSub;
  MenuBarController? _menuBar;
  StreamSubscription<String>? _menuActionSub;
  StreamSubscription<DetectedMeeting>? _alwaysSub;
  StreamSubscription<DetectedMeeting>? _autoSub;
  StreamSubscription<String>? _fnSub;
  DateTime? _fnDownAt;
  // True while a dictation started from the key or the floater is in flight:
  // its text is pasted at the cursor when it finishes.
  bool _pasteDictation = false;
  bool _fnStartedDictation = false;
  CommitmentsController? _commitments;
  CommitmentsBoard? _commitmentsBoard;
  PreparationController? _preparation;
  EventKitCalendarSource? _calendar;
  PersonalizationController? _personalization;
  List<DictationTranscriptSummary> _history = const [];
  String? _historyNext;
  List<DictationEntry> _entries = const [];
  String? _historyMessage;
  String? _historyText;
  bool _historyLoading = false;
  int _historyRequest = 0;
  List<AudioAssetRegistration> _savedAudio = const [];
  String? _audioNext;
  String? _audioMessage;
  bool _audioLoading = false;
  int _audioRequest = 0;

  @override
  void initState() {
    super.initState();
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'hotkeyFired' && mounted) {
        setState(() => _results['hotkeyDelivery'] = 'Cmd+Shift+V received');
      }
    });
    _loadModel();
    _syncDeveloper();
    unawaited(_openWorkspace());
    unawaited(
      McpHost.readAppVersion().then(
        (v) => Telemetry.instance.start(version: v),
      ),
    );
    _lifecycle = AppLifecycleListener(
      onExitRequested: () async {
        _recordQuit();
        return AppExitResponse.exit;
      },
      onDetach: _recordQuit,
    );
  }

  AppLifecycleListener? _lifecycle;
  bool _quitRecorded = false;

  void _recordQuit() {
    if (_quitRecorded) return;
    _quitRecorded = true;
    Telemetry.instance.event(
      'app.quit',
      counts: {'recording': _meetingCapture?.state.isActive == true ? 1 : 0},
    );
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    _semantics?.dispose();
    unawaited(_finishedSub?.cancel());
    unawaited(_recordRequestSub?.cancel());
    unawaited(_endRequestSub?.cancel());
    unawaited(_reviewSub?.cancel());
    unawaited(_menuActionSub?.cancel());
    unawaited(_alwaysSub?.cancel());
    unawaited(_autoSub?.cancel());
    unawaited(_fnSub?.cancel());
    _levelTimer?.cancel();
    _debugTimer?.cancel();
    _menuBar?.dispose();
    _channel.setMethodCallHandler(null);
    super.dispose();
  }

  Future<void> _runCheck(String name, [Map<String, Object?>? args]) async {
    try {
      final result = await _channel.invokeMethod<Object?>(name, args);
      if (!mounted) return;
      setState(() => _results[name] = result);
    } on PlatformException catch (e) {
      if (!mounted) return;
      setState(
        () => _results[name] = {
          'ok': false,
          'reason': 'PlatformException: ${e.message}',
        },
      );
    } on MissingPluginException {
      if (!mounted) return;
      setState(
        () =>
            _results[name] = {'ok': false, 'reason': 'channel not registered'},
      );
    }
  }

  Future<void> _runAll() async {
    setState(() => _running = true);
    await _runCheck('menuBarStatus');
    await _runCheck('hotkeyPermissionStatus');
    await _runCheck('registerHotkey');
    await _runCheck('focusInsertTest');
    await _runCheck('micPermissionStatus');
    await _runCheck('screenRecordingPermissionStatus');
    await _runCheck('speechPermissionStatus');
    await _runCheck('localSpeechRecognitionTest');
    await _runCheck('localEgressAudit');
    if (mounted) setState(() => _running = false);
  }

  Future<void> _checkSystemAudio() async {
    setState(() => _running = true);
    try {
      await _runCheck('systemAudioCaptureTest');
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Future<void> _transcribePublicSample() async {
    setState(() {
      _transcribing = true;
      _sampleTranscript = null;
      _sampleError = null;
    });
    try {
      final result = await _channel.invokeMapMethod<String, Object?>(
        'transcribePublicSample',
      );
      if (mounted) {
        setState(() => _sampleTranscript = result?['text'] as String?);
      }
    } on PlatformException catch (error) {
      if (mounted) setState(() => _sampleError = error.message);
    } on MissingPluginException {
      if (mounted) {
        setState(() => _sampleError = 'Speech service is unavailable.');
      }
    } finally {
      if (mounted) setState(() => _transcribing = false);
    }
  }

  /// Native bridges register just after Dart starts, so the first calls may find
  /// no handler yet; retry briefly instead of reporting the feature as missing.
  Future<T?> _invokeRetrying<T>(MethodChannel channel, String method) async {
    for (var attempt = 0; ; attempt++) {
      try {
        return await channel.invokeMethod<T>(method);
      } on MissingPluginException {
        if (attempt >= 10) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
    }
  }

  Future<void> _loadModel() async {
    final request = ++_modelRequest;
    try {
      final model = await _invokeRetrying<String>(
        _channel,
        'selectedTranscriptionModel',
      );
      final inventory = await _channel.invokeMapMethod<String, bool>(
        'transcriptionModelInventory',
      );
      if (mounted && request == _modelRequest) {
        setState(() {
          _selectedModel = model;
          _modelFiles = inventory ?? const {};
          _modelError = inventory == null
              ? 'Model files could not be checked.'
              : null;
        });
        await _refreshDictationReadiness();
      }
    } on PlatformException catch (error) {
      if (mounted && request == _modelRequest) {
        setState(() => _modelError = error.message);
      }
    } on MissingPluginException {
      if (mounted && request == _modelRequest) {
        setState(() => _modelError = 'Model settings are unavailable.');
      }
    }
  }

  Future<void> _selectModel(String model) async {
    final request = ++_modelRequest;
    try {
      final selected = await _channel.invokeMethod<String>(
        'selectTranscriptionModel',
        model,
      );
      if (mounted && request == _modelRequest) {
        setState(() {
          _selectedModel = selected;
          _modelError = null;
        });
        await _refreshDictationReadiness();
      }
    } on PlatformException catch (error) {
      if (mounted && request == _modelRequest) {
        setState(() => _modelError = error.message);
      }
    } on MissingPluginException {
      if (mounted && request == _modelRequest) {
        setState(() => _modelError = 'Model settings are unavailable.');
      }
    }
  }

  /// Starts recording the Mac's system audio plus the microphone, so the call
  /// is captured whichever app or helper process plays it. When the call app
  /// is known, its audio going quiet ends the recording.
  Future<void> _recordDetected(DetectedMeeting meeting) async {
    final capture = _meetingCapture;
    if (capture == null || capture.state.isActive) return;
    await capture.loadCapability();
    capture.selectSource(MeetingSourceInfo.systemAudio);
    capture.setMicEnabled(true);
    final started = await capture.start(meetingTitle: 'Meeting');
    if (started && meeting.pid > 0) await _detection?.watch(meeting);
  }

  /// Saves "always" or "never" for the app behind [meeting].
  Future<void> _setRuleFor(DetectedMeeting meeting, String rule) async {
    final settings = _aiSettings;
    final app = CallApp.forBundle(meeting.bundleId);
    if (settings == null || app == null) return;
    await settings.update(appRules: {...settings.appRules, app.id: rule});
  }

  static const _meetingAppHints = [
    'zoom',
    'teams',
    'webex',
    'chrome',
    'slack',
    'facetime',
    'discord',
  ];

  /// Menu-bar or pill "Record": the detected call, else the most call-like
  /// app currently producing audio.
  Future<void> _recordFromMenu() async {
    final capture = _meetingCapture;
    if (capture == null || capture.state.isActive) return;
    final pending = _detection?.pending;
    if (pending != null) {
      _detection!.accept();
      return;
    }
    await capture.loadSources();
    final call = capture.state.sources.where((s) {
      final name = s.name.toLowerCase();
      return !name.contains('recorder') && _meetingAppHints.any(name.contains);
    });
    await _recordDetected(
      call.isEmpty
          ? const DetectedMeeting(pid: 0, name: 'System audio')
          : DetectedMeeting(pid: call.first.pid, name: call.first.name),
    );
  }

  Timer? _levelTimer;

  // DEBUG-REMOTE: file-driven review harness (debug builds only).
  final _debugShotKey = GlobalKey();

  /// Harness only: lays the app out at this size so screenshots can be larger
  /// than the real window.
  Size? _debugSize;
  final _debugPage = ValueNotifier<String>('meetings');
  Timer? _debugTimer;

  /// Starts or stops the remote test commands to match the developer switch.
  void _syncDeveloper() {
    final on = _aiSettings?.developerTools ?? false;
    DevFlags.setting = on;
    if (DevFlags.enabled) {
      _semantics ??= WidgetsBinding.instance.ensureSemantics();
      if (_debugTimer == null) _startDebugRemote();
    } else {
      _debugTimer?.cancel();
      _debugTimer = null;
      _semantics?.dispose();
      _semantics = null;
    }
  }

  void _startDebugRemote() {
    if (!DevFlags.enabled) return;
    _debugTimer = Timer.periodic(const Duration(milliseconds: 700), (_) async {
      final file = File('/tmp/vw-cmd.txt');
      if (!file.existsSync()) return;
      final lines = file.readAsLinesSync();
      file.deleteSync();
      for (final line in lines) {
        File('/tmp/vw-cmd-log.txt').writeAsStringSync(
          '$line board=${_commitmentsBoard != null}\n',
          mode: FileMode.append,
        );
        final parts = line.trim().split(' ');
        try {
          switch (parts[0]) {
            case 'page':
              _debugPage.value = parts[1];
            case 'open':
              final m = _memory!.meetings[int.parse(parts[1])];
              await _memory!.openMeeting(
                meetingId: m.id,
                title: m.title,
                startedAt: m.startedAt,
              );
            case 'assets':
              final out = StringBuffer();
              for (final m in _memory!.meetings) {
                final page = await _store!.listAudioAssets(m.id, limit: 10);
                for (final reg in page.assets) {
                  final a = await _store!.inspectAudioAsset(reg.id);
                  out.writeln(
                    '${m.startedAt.toLocal()} ${a.sourceKind} label=${a.sourceLabel} '
                    'frames=${a.frameCount} rate=${a.format.sampleRateHz} '
                    'ch=${a.format.channels} state=${a.state}',
                  );
                }
              }
              File('/tmp/vw-assets.txt').writeAsStringSync(out.toString());
            case 'peaks':
              final m = _memory!.meetings[int.parse(parts[1])];
              final page = await _store!.listAudioAssets(m.id, limit: 10);
              final out = StringBuffer();
              for (final reg in page.assets) {
                final a = await _store!.inspectAudioAsset(reg.id);
                var after = -1;
                var chunkNo = 0;
                var peak = 0.0;
                var sum = 0.0;
                var n = 0;
                while (chunkNo < 400) {
                  final c = await _store!.readAudioChunks(
                    reg.id,
                    limit: 1,
                    afterSequence: after,
                  );
                  if (c.chunks.isEmpty) break;
                  final b = c.chunks.single.bytes;
                  final view = ByteData.sublistView(b);
                  final isF = a.format.encoding.name.startsWith('float');
                  final step = a.format.encoding.bytesPerSample;
                  for (var i = 0; i + step <= b.length; i += step * 16) {
                    final v = isF
                        ? view.getFloat32(i, Endian.little).abs()
                        : view.getInt16(i, Endian.little).abs() / 32768;
                    if (v > peak) peak = v;
                    sum += v;
                    n++;
                  }
                  final cur = c.nextAfterSequence;
                  if (cur == null) break;
                  after = cur;
                  chunkNo++;
                }
                out.writeln(
                  '${a.sourceKind} enc=${a.format.encoding.name} chunksRead=$chunkNo peak=${peak.toStringAsFixed(4)} mean=${(n == 0 ? 0 : sum / n).toStringAsFixed(5)}',
                );
              }
              File('/tmp/vw-peaks.txt').writeAsStringSync(out.toString());
            case 'speakers':
              final m = _memory!.meetings[int.parse(parts[1])];
              final r = await _store!.readCurrentTranscript(m.id);
              final counts = <String, int>{};
              for (final seg in r?.segments ?? const []) {
                counts[seg.speaker ?? 'null'] =
                    (counts[seg.speaker ?? 'null'] ?? 0) + 1;
              }
              File(
                '/tmp/vw-speakers.txt',
              ).writeAsStringSync('${m.title}: $counts model=${r?.modelId}\n');
            case 'retx':
              final m = _memory!.meetings[int.parse(parts[1])];
              await _meetingTranscription!.transcribeMeeting(m.id);
              final st = _meetingTranscription!.state;
              File('/tmp/vw-retx.txt').writeAsStringSync(
                '${st.phase} ${st.message} diar=${_meetingTranscription!.lastDiarizationNote}\n' +
                    st.assets
                        .map((a) => '${a.sourceKind} ${a.state} ${a.error}')
                        .join('\n'),
              );
            case 'tail':
              final m = _memory!.meetings[int.parse(parts[1])];
              final page = await _store!.listAudioAssets(m.id, limit: 10);
              final out = StringBuffer();
              final tx = SavedAudioTranscriber(_store!);
              for (final reg in page.assets) {
                final a = await _store!.inspectAudioAsset(reg.id);
                var after = -1;
                var n = 0;
                var frames = 0;
                while (frames < a.format.sampleRateHz * 20) {
                  final c = await _store!.readAudioChunks(
                    reg.id,
                    limit: 1,
                    afterSequence: after,
                  );
                  if (c.chunks.isEmpty) break;
                  frames += c.chunks.single.frames;
                  n++;
                  after = c.chunks.single.sequence;
                }
                final r = await tx.transcribe(
                  assetId: reg.id,
                  modelId: 'parakeet-ultra',
                  startSequence: n,
                  startFrame: frames,
                );
                out.writeln(
                  '${a.sourceKind} skipped chunks=$n frames=$frames tail segs=${r.segments.length} '
                  'firstStart=${r.segments.isEmpty ? null : r.segments.first.start} dur=${r.duration}',
                );
              }
              File('/tmp/vw-tail.txt').writeAsStringSync(out.toString());
            case 'scan':
              await _commitmentsBoard?.scan();
            case 'size':
              setState(
                () => _debugSize = Size(
                  double.parse(parts[1]),
                  double.parse(parts[2]),
                ),
              );
            case 'dictate':
              unawaited(_dictationAction());
            case 'snapfloater':
              await const MethodChannel('voiceweave/menubar')
                  .invokeMethod<void>('debugSnapshot', {
                    'path': parts[1],
                    'mode': parts[2],
                    'label': parts.sublist(3).join(' '),
                  });
            case 'toast':
              Toaster.instance.show(
                'Rejected 1 commitment',
                actionLabel: 'Undo',
                onAction: () {},
                duration: const Duration(seconds: 30),
              );
            case 'ui':
              debugUiAction.value = '';
              debugUiAction.value = parts[1];
            case 'seedempty':
              // Throwaway database only: empty recordings to try clean-up.
              for (var i = 0; i < 3; i++) {
                await _store!.createMeeting(
                  id: 'mock-empty-$i',
                  title: 'Meeting',
                  startedAt: DateTime.now().subtract(
                    Duration(hours: 2 + i, minutes: 7 * i),
                  ),
                );
              }
              await _memory!.refreshMeetings();
            case 'fakedict':
              // Screenshots only: invented dictations shown without storage.
              {
                final now = DateTime.now();
                const raw = [
                  (
                    'uh can you send the revised launch plan to the partners before friday and uh loop in finance',
                    'Can you send the revised launch plan to the partners before Friday and loop in Finance?',
                    4,
                  ),
                  (
                    'note to self the q4 review needs a slide on pria is hiring plan',
                    'Note to self: the Q4 review needs a slide on Priya\'s hiring plan.',
                    22,
                  ),
                  (
                    'thanks for the quick turnaround I I will look at it tonight',
                    'Thanks for the quick turnaround. I will look at it tonight.',
                    55,
                  ),
                  (
                    'remind me to book the offsite venue um by end of week',
                    'Remind me to book the offsite venue by end of week.',
                    190,
                  ),
                  (
                    'the sequel cipher migration is done and tests are green',
                    'The SQLCipher migration is done and tests are green.',
                    1500,
                  ),
                ];
                setState(() {
                  _history = [
                    for (final (i, r) in raw.indexed)
                      DictationTranscriptSummary(
                        id: 'fake$i',
                        modelId: 'mock',
                        createdAt: now
                            .subtract(Duration(minutes: r.$3))
                            .toUtc(),
                        isPartial: false,
                        preview: r.$1,
                      ),
                  ];
                  _historyNext = null;
                  _entries = [
                    for (final (i, r) in raw.indexed)
                      (
                        id: 'fake$i',
                        text: r.$2,
                        original: r.$1,
                        at: now.subtract(Duration(minutes: r.$3)),
                      ),
                  ];
                });
              }
            case 'vocabseed':
              for (final v in const [
                ('pria, prea, pree ya', 'Priya Raman'),
                ('sequel cipher, sql cipher', 'SQLCipher'),
                ('voice wave, voice we\'ve', 'Voice Weave'),
                ('queue four, Q four', 'Q4'),
              ]) {
                await _personalization!.addVocabularyTerm(
                  term: v.$2,
                  spokenForm: v.$1,
                );
              }
            case 'stat':
              {
                final i = _commitmentsBoard!.items[int.parse(parts[1])];
                await _commitmentsBoard!.setStatus(i.item, parts[2]);
              }
            case 'acceptall':
              await _commitmentsBoard!.setStatusMany([
                for (final i in _commitmentsBoard!.items)
                  if (i.item.status == 'proposed' && i.meeting.id == parts[1])
                    i.item,
              ], 'open');
            case 'section':
              debugSettingsSection.value = parts[1];
            case 'resum':
              {
                final m = _memory!.meetings[int.parse(parts[1])];
                await _autopilot!.rerun(
                  meetingId: m.id,
                  title: m.title,
                  startedAt: m.startedAt,
                  template: _aiSettings!.template,
                );
                await _memory!.openMeeting(
                  meetingId: m.id,
                  title: m.title,
                  startedAt: m.startedAt,
                );
              }
            case 'sugseed':
              {
                const lines = [
                  'Thanks for joining. Priya, can you start with the budget?',
                  'Sure. Pria will share the numbers after the call.',
                  'Great, Priya mentioned the Q4 plan with Lumen Health too.',
                  'Prea said Lumen Health wants an update on Friday.',
                  'Okay, Priya will send it, and Lumen Health gets a call.',
                ];
                await _store!.createMeeting(
                  id: 'mock-sug',
                  title: 'Budget sync',
                  startedAt: DateTime.now().subtract(const Duration(hours: 5)),
                );
                await _store!.appendTranscriptRevision(
                  meetingId: 'mock-sug',
                  revisionId: 'mock-sug-rev',
                  modelId: 'mock',
                  createdAt: DateTime.now(),
                  segments: [
                    for (final (i, l) in lines.indexed)
                      TranscriptSegment(
                        id: 'sug-$i',
                        text: l,
                        start: Duration(seconds: i * 6),
                        end: Duration(seconds: i * 6 + 5),
                        speaker: i.isEven ? 'Them' : 'You',
                      ),
                  ],
                );
                await _memory!.refreshMeetings();
              }
            case 'clearinbox':
              await _commitmentsBoard!.setStatusMany([
                for (final i in _commitmentsBoard!.items)
                  if (i.item.status == 'proposed') i.item,
              ], 'dropped');
            case 'sugopen':
              debugOpenSuggestion.value = int.parse(parts[1]);
            case 'sugload':
              await _personalization!.loadSuggestions();
            case 'setting':
              {
                final st = _aiSettings!;
                switch (parts[1]) {
                  case 'topBar':
                    await st.update(topBar: parts[2]);
                }
              }
            case 'detect':
              _detection?.debugSimulateDetected(parts.sublist(1).join(' '));
            case 'mocktitles':
              for (final m in mockMeetings(DateTime.now())) {
                await _store!.renameMeeting(m.id, m.title);
              }
              await _memory!.refreshMeetings();
              await _commitmentsBoard?.load();
            case 'seed':
              // Throwaway database only: invented meetings for screenshots.
              await seedMockMeetings(_store!);
              await _memory!.refreshMeetings();
              for (final m in List.of(_memory!.meetings)) {
                if (!m.id.startsWith('mock-')) continue;
                await _autopilot!.rerun(
                  meetingId: m.id,
                  title: m.title,
                  startedAt: m.startedAt,
                  template: _aiSettings!.template,
                );
                File('/tmp/vw-seed.txt').writeAsStringSync(
                  '${m.id} ${_autopilot!.status.stage} ${_autopilot!.status.message}\n',
                  mode: FileMode.append,
                );
              }
              await _memory!.refreshMeetings();
              await _commitmentsBoard?.load();
            case 'acceptseed':
              // Throwaway database only: sorts some proposals into Mine and
              // Follow up so the Focus screen can be captured.
              {
                final board = _commitmentsBoard!;
                final open = [
                  for (final i in board.items)
                    if (i.stage == Stage.review) i.item,
                ];
                for (var k = 0; k < open.length; k++) {
                  await board.setStatus(open[k], k < 4 ? 'mine' : 'followup');
                }
              }
            case 'selectfocus':
              // Debug only: ticks the first N accepted commitments.
              _commitmentsBoard!.setSelected([
                for (final i
                    in _commitmentsBoard!.items
                        .where((i) => i.item.status == 'mine')
                        .take(int.parse(parts[1])))
                  i.item.id,
              ], true);
            case 'startsession':
              // Throwaway database only: starts a Copilot session for the
              // ticked commitments and records the outcome.
              {
                final board = _commitmentsBoard!;
                final seen = <String, CopilotMeeting>{};
                for (final i in board.items) {
                  if (!board.selected.contains(i.item.id)) continue;
                  seen[i.meeting.id] = CopilotMeeting(
                    id: i.meeting.id,
                    title: i.meeting.title,
                    startedAt: i.meeting.startedAt,
                    summary: true,
                    transcript: true,
                  );
                }
                final r = await board.workWithCopilot(
                  context: CopilotContext(meetings: seen.values.toList()),
                );
                File('/tmp/vw-session.txt').writeAsStringSync(
                  'problem=${r.problem} files=${r.files}\n',
                  mode: FileMode.append,
                );
              }
            case 'selectlast':
              // Debug only: ticks the last accepted commitment.
              _commitmentsBoard!.setSelected([
                _commitmentsBoard!.items
                    .lastWhere((i) => i.item.status == 'mine')
                    .item
                    .id,
              ], true);
            case 'notify':
              // Debug only: posts the Summary-ready macOS notification.
              await _detection?.postSummaryNotification(
                'Voice Weave',
                _autopilotSummaryLine(_autopilot!),
              );
            case 'dedupe':
              // Throwaway database only: merges duplicate proposed commitments.
              {
                final n = await MeetingAutopilot.mergeExistingDuplicates(
                  _store!,
                );
                await _commitmentsBoard?.load();
                File('/tmp/vw-dedupe.txt').writeAsStringSync('merged=$n\n');
              }
            case 'autorun':
              // Throwaway database only: the automatic post-meeting run.
              {
                final m = _memory!.meetings[int.parse(parts[1])];
                await _autopilot!.run(
                  meetingId: m.id,
                  title: m.title,
                  startedAt: m.startedAt,
                );
              }
            case 'tplinfo':
              File('/tmp/vw-tpl.txt').writeAsStringSync(
                'template=${_autopilot!.lastTemplateName} auto=${_autopilot!.lastTemplateAutoPicked} '
                'merged=${_autopilot!.lastMergedCount} commitments=${_autopilot!.lastCommitmentCount} '
                'status=${_autopilot!.status.stage} ${_autopilot!.status.message}\n',
              );
            case 'focustab':
              debugFocusTab.value = int.parse(parts[1]);
            case 'importvaani':
              // Throwaway database only: runs the Vaani importer on a folder.
              {
                final r = await VaaniImporter(_store!).importFrom(
                  Directory(parts[1]),
                  since: DateTime.now().subtract(const Duration(days: 365)),
                );
                await _memory!.refreshMeetings();
                var assets = 0;
                for (final m in r.recent) {
                  final pg = await _store!.listAudioAssets(m.id, limit: 25);
                  for (final a in pg.assets) {
                    final x = await _store!.inspectAudioAsset(a.id);
                    assets++;
                    File('/tmp/vw-import.txt').writeAsStringSync(
                      'asset ${a.sourceKind} frames=${x.frameCount} state=${x.state}\n',
                      mode: FileMode.append,
                    );
                  }
                }
                File('/tmp/vw-import.txt').writeAsStringSync(
                  'imported=${r.imported} skipped=${r.skipped} failed=${r.failed} audio=${r.audioAdded} recent=${r.recent.length} assets=$assets\n',
                  mode: FileMode.append,
                );
              }
            case 'clearqueue':
              // Throwaway database only: drops failed jobs so screenshots
              // do not carry the queue warning.
              for (final j in List.of(_queue!.failedJobs)) {
                await _queue!.dismiss(j.kind, j.id);
              }
            case 'tab':
              debugMeetingTab.value = int.parse(parts[1]);
            case 'filter':
              _commitmentsBoard?.setFilter(Stage.values.byName(parts[1]));
            case 'shot':
              // An occluded window schedules no frames, so force one.
              WidgetsBinding.instance.scheduleForcedFrame();
              await Future<void>.delayed(const Duration(milliseconds: 700));
              WidgetsBinding.instance.scheduleForcedFrame();
              await WidgetsBinding.instance.endOfFrame;
              final boundary =
                  _debugShotKey.currentContext!.findRenderObject()
                      as RenderRepaintBoundary;
              final image = await boundary.toImage(pixelRatio: 2);
              final data = await image.toByteData(format: ImageByteFormat.png);
              File(parts[1]).writeAsBytesSync(data!.buffer.asUint8List());
          }
        } catch (e) {
          File('/tmp/vw-cmd-error.txt').writeAsStringSync('$line -> $e');
        }
      }
    });
  }

  AutopilotStage? _lastAutopilotStage;

  /// Keeps the floating pill informed, so results show without opening the app.
  void _onAutopilotChanged() {
    final autopilot = _autopilot;
    if (autopilot == null) return;
    final stage = autopilot.status.stage;
    _syncMenuBar();
    if (stage == _lastAutopilotStage) return;
    _lastAutopilotStage = stage;
    if (stage == AutopilotStage.done) {
      // Only the automatic post-meeting run announces itself; a manual rerun
      // ends with a quoted template name and the user is already watching it.
      final message = autopilot.status.message ?? '';
      if (message.startsWith('"')) return;
      final line = _autopilotSummaryLine(autopilot);
      _menuBar?.toast(line);
      // The floater cannot tell Dart when its toast fades, so only "shown".
      Telemetry.instance.event(
        'toast.shown',
        meetingId: autopilot.lastMeetingId,
        labels: {'surface': 'menubar', 'kind': 'summary_ready'},
      );
      unawaited(_announceReady(line, autopilot.lastMeetingId));
    } else if (stage == AutopilotStage.error) {
      _menuBar?.toast(autopilot.status.message ?? 'Something went wrong');
    }
  }

  /// Takes the user straight to the Inbox when a meeting is ready. A live
  /// recording is never interrupted, and with the setting off the notification
  /// is the fallback.
  Future<void> _announceReady(String line, String? meetingId) async {
    final recording = _meetingCapture?.state.isActive ?? false;
    final wants = _aiSettings?.focusWhenReady ?? true;
    if (wants && !recording) {
      final ok = await (_detection?.bringToFront() ?? Future.value(false));
      Telemetry.instance.event(
        'focus.bring_to_front',
        outcome: ok ? Telemetry.outcomeOk : Telemetry.outcomeFailed,
        meetingId: meetingId,
      );
      if (ok) {
        _openInbox();
        return;
      }
    } else {
      Telemetry.instance.event(
        'focus.bring_to_front',
        outcome: Telemetry.outcomeSkipped,
        meetingId: meetingId,
        labels: {'reason': recording ? 'recording' : 'setting_off'},
      );
    }
    await (_detection?.postSummaryNotification(
          'Voice Weave',
          line,
          meetingId: meetingId,
        ) ??
        Future.value());
  }

  /// One line telling the user what was automated and what to review.
  String _autopilotSummaryLine(MeetingAutopilot autopilot) {
    if ((autopilot.status.message ?? '').startsWith('Transcript ready')) {
      return 'Transcript ready';
    }
    final name = autopilot.lastTemplateName;
    final template = name == null
        ? 'Summary ready'
        : autopilot.lastTemplateAutoPicked
        ? 'Summary ready ($name template, picked for you)'
        : 'Summary ready ($name template)';
    final n = autopilot.lastCommitmentCount;
    final merged = autopilot.lastMergedCount;
    final parts = <String>[
      if (n > 0) '$n commitment${n == 1 ? '' : 's'} to review',
      if (merged > 0) '$merged duplicate${merged == 1 ? '' : 's'} merged',
    ];
    return parts.isEmpty ? template : '$template · ${parts.join(', ')}';
  }

  /// Switches the main window to the Inbox page.
  void _openInbox() {
    _debugPage.value = _debugPage.value == 'inbox' ? 'commitments' : 'inbox';
  }

  void _syncMenuBar() {
    final capture = _meetingCapture;
    if (capture == null) return;
    final recording = capture.state.isActive;
    if (recording && _levelTimer == null) {
      _levelTimer = Timer.periodic(const Duration(milliseconds: 120), (_) {
        _menuBar?.setLevels(capture.sourceLevel.value, capture.micLevel.value);
        // Let the meter fall back between chunks instead of sticking.
        capture.sourceLevel.value *= 0.6;
        capture.micLevel.value *= 0.6;
      });
    } else if (!recording) {
      _levelTimer?.cancel();
      _levelTimer = null;
    }
    final dictating =
        _dictationState?.phase == DictationPhase.recording ||
        _dictationState?.phase == DictationPhase.preparing;
    final stage = _autopilot?.status.stage;
    final dictationPhase = _dictationState?.phase;
    final dictationBusy =
        _pasteDictation &&
        (dictationPhase == DictationPhase.stopping ||
            dictationPhase == DictationPhase.transcribing ||
            dictationPhase == DictationPhase.saving);
    final working =
        dictationBusy ||
        stage == AutopilotStage.transcribing ||
        stage == AutopilotStage.summarizing;
    final message = _autopilot?.status.message ?? '';
    final label = dictationBusy
        ? 'Transcribing your dictation'
        : message.contains('commitments')
        ? 'Finding commitments'
        : message.contains('summary')
        ? 'Writing the summary'
        : 'Transcribing the call';
    final floater = recording
        ? 'recording'
        : dictating
        ? 'dictating'
        : working
        ? 'working'
        : (_detection?.pending != null ? 'ready' : 'idle');
    unawaited(
      _menuBar?.setState(
        recording: recording,
        floater: floater,
        label: floater == 'ready'
            ? (CallApp.forBundle(_detection?.pending?.bundleId)?.shortName ??
                  _detection?.pending?.name ??
                  '')
            : label,
      ),
    );
  }

  Future<void> _openWorkspace() async {
    if (_openingWorkspace || _store != null) return;
    setState(() {
      _openingWorkspace = true;
      _workspaceAttempted = true;
      _workspaceError = null;
    });
    try {
      final store = await EncryptedMeetingStore.open();
      final aiSettings = await AiSettings.load();
      final flow = DictationFlow(
        store,
        selectedModel: () => _selectedModel,
        onTranscriptSaved: () => unawaited(_loadHistory()),
        onAudioSaved: () => unawaited(_loadAudio()),
        onFailed: (assetId, stage, message, memoryBusy) => unawaited(
          _queue?.enqueue(
                QueueJob(
                  kind: JobKind.dictation,
                  id: assetId,
                  stage: stage,
                  // Memory pressure retries by itself; anything else waits
                  // for the user to press Retry.
                  failed: !memoryBusy,
                  message: message,
                ),
              ) ??
              Future.value(),
        ),
        onState: (state) {
          if (mounted) {
            final previous = _dictationState?.phase;
            setState(() {
              _dictationState = state;
              _copyError = null;
            });
            _syncMenuBar();
            if (previous != state.phase) unawaited(_finishDictation(state));
          }
        },
      );
      if (!mounted) {
        await flow.close();
        return;
      }
      McpHost.instance.configure(
        McpServices(
          store: store,
          settings: () => _aiSettings ?? aiSettings,
          autopilot: () => _autopilot,
          capture: () => _meetingCapture,
          onChanged: () async => _commitmentsBoard?.load(),
          appVersion: McpHost.readAppVersion,
          queue: () => _queue,
        ),
      );
      unawaited(McpHost.instance.start());
      setState(() {
        _store = store;
        _memory = MemoryController(store);
        _meetingCapture = MeetingCaptureController(store)
          ..loadCapability().then((_) => _meetingCapture?.loadSources());
        _meetingTranscription = MeetingTranscriptionController(
          store,
          diarizeEnabled: () => _aiSettings?.tellSpeakersApart ?? false,
        );
        _aiSettings = aiSettings;
        aiSettings.addListener(_syncDeveloper);
        _syncDeveloper();
        var lastConsent = aiSettings.recordingConsent;
        aiSettings.addListener(() {
          if (aiSettings.recordingConsent != lastConsent) {
            lastConsent = aiSettings.recordingConsent;
            unawaited(_syncConsent());
          }
        });
        unawaited(_syncConsent().then((_) => _warmUpModels()));
        _autopilot = MeetingAutopilot(
          store: store,
          transcription: _meetingTranscription!,
          memory: _memory!,
          settings: aiSettings,
        );
        final detection = MeetingDetectionController();
        _detection = detection;
        _meetingCapture!.addListener(() {
          if (_meetingCapture!.state.phase == MeetingCapturePhase.recording &&
              !aiSettings.systemAudioVerified) {
            unawaited(aiSettings.update(systemAudioVerified: true));
          }
          final active = _meetingCapture!.state.isActive;
          unawaited(detection.setCaptureActive(active));
          if (!active) unawaited(detection.watch(null));
        });
        final menuBar = MenuBarController();
        _menuBar = menuBar;
        _menuActionSub = menuBar.actions.listen((action) {
          if (action == 'dictate') {
            unawaited(_onFn('down').then((_) => _onFn('up')));
          } else if (action == 'stop') {
            final capture = _meetingCapture;
            if (capture != null && capture.state.isActive) {
              unawaited(capture.stop());
            }
          } else if (action == 'always' || action == 'never') {
            final pending = detection.pending;
            if (pending != null) {
              unawaited(_setRuleFor(pending, action));
              if (action == 'always') {
                unawaited(_recordFromMenu());
              } else {
                unawaited(detection.dismiss());
              }
            }
          } else if (action == 'review') {
            _openInbox();
          } else if (action == 'notnow') {
            unawaited(detection.dismiss());
          } else {
            unawaited(_recordFromMenu());
          }
        });
        _fnSub = menuBar.fnEvents.listen(_onFn);
        _autopilot!.addListener(_onAutopilotChanged);
        void applyFloaterSetting() =>
            _menuBar?.setVisible(aiSettings.showFloater);
        aiSettings.addListener(applyFloaterSetting);
        applyFloaterSetting();
        _meetingCapture!.addListener(_syncMenuBar);
        detection.addListener(_syncMenuBar);
        _reviewSub = detection.reviewRequests.listen((_) {
          _openInbox();
          Telemetry.instance.event(
            'notification.inbox_opened',
            labels: {'via': 'review_action'},
          );
        });
        unawaited(detection.recordNotificationAuthorization());
        _endRequestSub = detection.endRequests.listen((_) {
          final capture = _meetingCapture;
          if (capture != null &&
              capture.state.phase == MeetingCapturePhase.recording) {
            unawaited(capture.stop());
          }
        });
        void pushRules() => unawaited(detection.setRules(aiSettings.appRules));
        aiSettings.addListener(pushRules);
        pushRules();
        _alwaysSub = detection.alwaysChosen.listen(
          (m) => unawaited(_setRuleFor(m, 'always')),
        );
        _autoSub = detection.autoStarted.listen(
          (m) => _menuBar?.toast(
            'Recording ${m.name}. Change in Settings > Meetings',
          ),
        );
        _recordRequestSub = detection.recordRequests.listen(
          (meeting) => unawaited(_recordDetected(meeting)),
        );
        aiSettings.addListener(
          () => unawaited(
            aiSettings.detectMeetings
                ? detection.enable()
                : detection.disable(),
          ),
        );
        if (aiSettings.detectMeetings) unawaited(detection.enable());
        final queue = ProcessingQueue(
          memoryNormal: () async {
            try {
              return await _dictationChannel.invokeMethod<bool>(
                    'memoryPressureNormal',
                  ) ??
                  false;
            } on PlatformException {
              return false;
            } on MissingPluginException {
              return false;
            }
          },
          runner: _runQueuedJob,
        );
        _queue = queue;
        queue.addListener(() {
          if (mounted) setState(() {});
        });
        unawaited(queue.load().then((_) => _recoverUnfinishedDictations()));
        unawaited(McpHost.sweepStale());
        Future<void>.delayed(
          const Duration(seconds: 10),
          _importVaaniIfRequested,
        );
        _finishedSub = _meetingCapture!.finishedMeetings.listen(
          (meetingId) => unawaited(_runAfterRecording(meetingId)),
        );
        _commitments = CommitmentsController(store: store);
        _commitmentsBoard = CommitmentsBoard(store)
          ..backfill = () => _autopilot!.backfill(limit: 10);
        // Quietly title and scan a few older meetings once the app is idle.
        Future<void>.delayed(
          const Duration(seconds: 45),
          () => unawaited(_autopilot?.backfill(limit: 3) ?? Future.value()),
        );
        _calendar = EventKitCalendarSource();
        _preparation = PreparationController(
          store: store,
          calendarSource: _calendar!,
        );
        _personalization = PersonalizationController(store: store);
        _dictationFlow = flow;
        _dictationState = flow.state;
      });
      await Future.wait([_loadHistory(), _loadAudio()]);
    } on StorageFailure catch (error) {
      if (mounted) setState(() => _workspaceError = error.message);
    } catch (_) {
      if (mounted) {
        setState(() => _workspaceError = 'Could not open the local workspace.');
      }
    } finally {
      if (mounted) setState(() => _openingWorkspace = false);
    }
  }

  Future<void> _refreshDictationReadiness() async {
    final request = ++_readinessRequest;
    final model = _selectedModel;
    try {
      final personal =
          await _invokeRetrying<bool>(
            _dictationChannel,
            'personalUseEnabled',
          ) ??
          false;
      if (mounted && request == _readinessRequest && personal != _personalUse) {
        setState(() => _personalUse = personal);
      }
      final available = await _dictationChannel.invokeMethod<bool>(
        'privateProcessingAvailable',
      );
      final modelReady = available == true && model != null
          ? await _dictationChannel.invokeMethod<bool>(
              'modelProcessingAvailable',
              model,
            )
          : false;
      if (!mounted || request != _readinessRequest || _selectedModel != model) {
        return;
      }
      setState(() {
        _dictationReady =
            available == true &&
            modelReady == true &&
            _modelFiles[model] == true;
        _dictationReadiness = available != true
            ? 'Agree to the recording terms in Settings > Privacy & data to enable dictation.'
            : modelReady != true
            ? 'This model is unavailable. Choose Parakeet in Settings.'
            : _modelFiles[model] != true
            ? 'The selected model files are unavailable.'
            : 'Ready to prepare dictation.';
      });
    } on PlatformException catch (error) {
      if (mounted && request == _readinessRequest && _selectedModel == model) {
        setState(() {
          _dictationReady = false;
          _dictationReadiness =
              error.message ?? 'Dictation readiness is unavailable.';
        });
      }
    } on MissingPluginException {
      if (mounted && request == _readinessRequest && _selectedModel == model) {
        setState(() {
          _dictationReady = false;
          _dictationReadiness = 'Dictation is unavailable on this platform.';
        });
      }
    }
  }

  SectionState _dictationSection() {
    final flow = _dictationFlow;
    final state = _dictationState;
    if (flow == null || state == null) {
      if (_openingWorkspace) {
        return const SectionState(
          status: CapabilityStatus.loading,
          message: 'Opening the encrypted workspace.',
        );
      }
      if (_workspaceError != null) {
        return SectionState(
          status: CapabilityStatus.error,
          message: _workspaceError!,
          actionLabel: 'Retry workspace',
        );
      }
      return SectionState(
        status: CapabilityStatus.needsSetup,
        message: _dictationReady
            ? 'Open the encrypted workspace before starting.'
            : '$_dictationReadiness Open the workspace to view saved history.',
        actionLabel: 'Open workspace',
      );
    }
    final suggested = state.suggestedText;
    final details = state.transcript == null
        ? const <String>[]
        : <String>[
            if (suggested != null && suggested != state.transcript) ...[
              'Source (verbatim): ${state.transcript}',
              'Suggested: $suggested',
            ] else
              state.transcript!,
            ...?state.renderingNotes,
          ];
    final message = _copyError ?? state.message;
    return switch (state.phase) {
      DictationPhase.preparing => SectionState(
        status: CapabilityStatus.working,
        message: message,
        actionLabel: 'Cancel',
      ),
      DictationPhase.recording => SectionState(
        status: CapabilityStatus.recording,
        message: message,
        actionLabel: 'Stop recording',
      ),
      DictationPhase.stopping => SectionState(
        status: CapabilityStatus.loading,
        message: message,
      ),
      DictationPhase.recovery => SectionState(
        status: CapabilityStatus.error,
        message: message,
        actionLabel: 'Recover audio',
      ),
      DictationPhase.loadingSavedAudio => SectionState(
        status: CapabilityStatus.loading,
        message: message,
      ),
      DictationPhase.needsStop => SectionState(
        status: CapabilityStatus.error,
        message: message,
        actionLabel: 'Stop and save',
      ),
      DictationPhase.needsTargetCleanup => SectionState(
        status: CapabilityStatus.error,
        message: message,
        actionLabel: 'Discard target',
        details: details,
      ),
      DictationPhase.transcribing => SectionState(
        status: CapabilityStatus.working,
        message: message,
        actionLabel: 'Cancel transcription',
        progress: state.progress,
        progressLabel: 'Audio submitted; transcription may still be running.',
      ),
      DictationPhase.saving => SectionState(
        status: CapabilityStatus.loading,
        message: message,
      ),
      DictationPhase.saveFailed => SectionState(
        status: CapabilityStatus.error,
        message: message,
        actionLabel: 'Retry saving transcript',
        details: details,
      ),
      DictationPhase.needsProtectionRelease => SectionState(
        status: CapabilityStatus.error,
        message: message,
        actionLabel: 'Retry finishing',
      ),
      DictationPhase.workerStopUnconfirmed => SectionState(
        status: CapabilityStatus.error,
        message: message,
      ),
      DictationPhase.review => SectionState(
        status: _dictationReady
            ? CapabilityStatus.available
            : CapabilityStatus.unavailable,
        message: state.transcript == null || state.transcript!.trim().isEmpty
            ? message
            : 'Done. The text was pasted at your cursor and copied to the '
                  'clipboard.',
        details: details,
      ),
      DictationPhase.error => SectionState(
        status: CapabilityStatus.error,
        message: message,
        actionLabel: !_dictationReady
            ? null
            : flow.canRetryTranscription
            ? 'Retry transcription'
            : null,
        details: details,
      ),
      DictationPhase.ready => SectionState(
        status: _dictationReady
            ? CapabilityStatus.available
            : CapabilityStatus.unavailable,
        message: _dictationReady
            ? 'Press Fn to dictate: hold to talk, or tap to start and tap to '
                  'stop. The text goes into the app you are using.'
            : _dictationReadiness,
      ),
    };
  }

  /// When a key- or floater-started dictation finishes, puts the text at the
  /// cursor (and on the clipboard) and says so on the floater. Nobody has to
  /// open the app.
  Future<void> _finishDictation(DictationFlowState state) async {
    if (!_pasteDictation) return;
    if (state.phase == DictationPhase.ready) {
      _pasteDictation = false; // Cancelled before anything was said.
      return;
    }
    if (state.phase != DictationPhase.review &&
        state.phase != DictationPhase.error) {
      return;
    }
    _pasteDictation = false;
    final text = (state.suggestedText ?? '').trim().isNotEmpty
        ? state.suggestedText!
        : (state.transcript ?? '');
    if (text.trim().isEmpty) {
      _menuBar?.toast(
        state.phase == DictationPhase.error ? state.message : 'Nothing heard',
      );
      return;
    }
    final pasted = await _menuBar?.pasteText(text) ?? false;
    _menuBar?.toast(
      pasted ? 'Pasted at your cursor' : 'Copied · press ⌘V to paste',
    );
  }

  /// Fn: hold to talk (released after a hold stops it), or tap to start and
  /// tap again to stop.
  Future<void> _onFn(String event) async {
    final flow = _dictationFlow;
    final phase = _dictationState?.phase;
    if (flow == null) return;
    final recording =
        phase == DictationPhase.recording || phase == DictationPhase.preparing;
    if (event == 'down') {
      _fnDownAt = DateTime.now();
      if (recording) {
        _fnStartedDictation = false;
        await _dictationAction();
      } else if (phase == DictationPhase.ready ||
          phase == DictationPhase.review ||
          phase == DictationPhase.error) {
        // After an error Fn must still start a fresh dictation, not go dead.
        _fnStartedDictation = true;
        _pasteDictation = true;
        if (phase == DictationPhase.error) {
          await flow.start();
        } else {
          await _dictationAction();
        }
      }
    } else if (event == 'up' && _fnStartedDictation) {
      final held = DateTime.now().difference(_fnDownAt ?? DateTime.now());
      _fnStartedDictation = false;
      if (held > const Duration(milliseconds: 600)) await _dictationAction();
    }
  }

  /// Copies the full text of one of the recent dictations.
  /// Reads each dictation's full text and shows it cleaned up (fillers out,
  /// your vocabulary applied); the raw transcript stays available beside it.
  Future<void> _buildEntries() async {
    final store = _store;
    if (store == null) return;
    final shown = List.of(_history);
    final vocabulary = <VocabularyTerm>[];
    try {
      String? after;
      do {
        final page = await store.listVocabularyTerms(limit: 25, afterId: after);
        vocabulary.addAll(page.terms);
        after = page.nextAfterId;
      } while (after != null && vocabulary.length < vocabularyApplyMaxTerms);
    } catch (_) {
      // Without the vocabulary the text is still cleaned of fillers.
    }
    final out = <DictationEntry>[];
    for (final t in shown) {
      try {
        final full = await store.readDictationTranscript(t.id);
        final rendering = renderForTarget(
          sourceText: full.text,
          vocabulary: vocabulary,
          appStyle: 'clean-up',
        );
        out.add((
          id: t.id,
          text: rendering.suggestedText,
          original: full.text,
          at: t.createdAt.toLocal(),
        ));
      } catch (_) {
        out.add((
          id: t.id,
          text: t.preview,
          original: t.preview,
          at: t.createdAt.toLocal(),
        ));
      }
    }
    if (mounted) setState(() => _entries = out);
  }

  /// Removes one dictation's text and audio, then refreshes the list.
  Future<bool> _deleteDictationById(String id) async {
    final store = _store;
    if (store == null) return false;
    try {
      final transcript = await store.readDictationTranscript(id);
      await store.deleteDictationAsset(transcript.assetId);
      await _loadHistory();
      return true;
    } catch (error) {
      Toaster.instance.show(_localError(error));
      return false;
    }
  }

  Future<void> _copyDictationById(String id) async {
    final store = _store;
    if (store == null) return;
    try {
      final cleaned = _entries.where((e) => e.id == id).firstOrNull?.text;
      final text = cleaned ?? (await store.readDictationTranscript(id)).text;
      await Clipboard.setData(ClipboardData(text: text));
      _menuBar?.toast('Copied');
    } catch (_) {
      _menuBar?.toast('Could not copy that dictation');
    }
  }

  String _dictationStatusLine() {
    return switch (_dictationState?.phase) {
      DictationPhase.preparing => 'Getting ready…',
      DictationPhase.recording => 'Listening…',
      DictationPhase.stopping ||
      DictationPhase.transcribing ||
      DictationPhase.saving => 'Transcribing…',
      DictationPhase.error || DictationPhase.saveFailed =>
        _dictationState!.message.isEmpty
            ? 'Something went wrong'
            : _dictationState!.message,
      _ => 'Ready',
    };
  }

  /// After a recording: hand over what live transcription already did, then
  /// run the automatic steps.
  Future<void> _runAfterRecording(String meetingId) async {
    _meetingTranscription?.precomputed =
        _meetingCapture?.liveCommits ?? const {};
    // Queued rather than run directly, so a busy Mac or a second call that
    // ends meanwhile never drops this one.
    await _queue?.enqueue(
      QueueJob(kind: JobKind.meeting, id: meetingId, title: 'Meeting'),
    );
  }

  /// Puts recent microphone recordings that never got a transcript (for
  /// example after a memory-pressure failure) back in line, so nothing said
  /// in the last day is lost. Runs once at start-up.
  /// A folder path in VoiceWeave/import_vaani.txt starts the Vaani import
  /// once at launch, then the file is removed.
  Future<void> _importVaaniIfRequested() async {
    final store = _store, memory = _memory, board = _commitmentsBoard;
    final autopilot = _autopilot, settings = _aiSettings;
    if (store == null ||
        memory == null ||
        board == null ||
        autopilot == null ||
        settings == null) {
      return;
    }
    final dir = await getApplicationSupportDirectory();
    final cleanup = File('${dir.path}/VoiceWeave/cleanup_old.txt');
    if (await cleanup.exists()) {
      await cleanup.delete();
      final n = await removeMeetingsOlderThan(
        store,
        DateTime.now().subtract(const Duration(days: 7)),
      );
      await memory.refreshMeetings();
      await board.load();
      File('${dir.path}/VoiceWeave/import_vaani.log').writeAsStringSync(
        'Removed $n meetings older than 7 days.\n',
        mode: FileMode.append,
      );
    }
    if (DevFlags.enabled) await _auditIfRequested(store, dir.path);
    final dedupe = File('${dir.path}/VoiceWeave/merge_duplicates.txt');
    if (await dedupe.exists()) {
      await dedupe.delete();
      final n = await MeetingAutopilot.mergeExistingDuplicates(store);
      await board.load();
      File('${dir.path}/VoiceWeave/import_vaani.log').writeAsStringSync(
        'Merged $n duplicate commitments.\n',
        mode: FileMode.append,
      );
    }
    final request = File('${dir.path}/VoiceWeave/import_vaani.txt');
    final log = File('${dir.path}/VoiceWeave/import_vaani.log');
    if (!await request.exists()) return;
    final path = (await request.readAsString()).trim();
    await request.delete();
    String line;
    try {
      line = await runVaaniImport(
        store: store,
        memory: memory,
        board: board,
        autopilot: autopilot,
        settings: settings,
        path: path,
        onStatus: (t) => log.writeAsStringSync('$t\n', mode: FileMode.append),
      );
    } catch (e) {
      line = 'Import failed: ${e.runtimeType}';
    }
    log.writeAsStringSync('$line\n', mode: FileMode.append);
    _menuBar?.toast(line);
  }

  /// Debug aid. `audit.txt` in the VoiceWeave folder writes `audit.log`: one
  /// line per meeting (length of audio, transcript size and speakers).
  /// `retranscribe.txt` holds meeting ids, one per line, to transcribe again.
  Future<void> _auditIfRequested(
    EncryptedMeetingStore store,
    String support,
  ) async {
    final retry = File('$support/VoiceWeave/retranscribe.txt');
    final audit = File('$support/VoiceWeave/audit.txt');
    final outFile = File('$support/VoiceWeave/audit.log');
    if (await retry.exists()) {
      final ids = (await retry.readAsLines()).where((l) => l.trim().isNotEmpty);
      await retry.delete();
      for (final id in ids) {
        final t0 = DateTime.now();
        try {
          final ticker = Timer.periodic(const Duration(seconds: 15), (_) {
            final st = _meetingTranscription?.state;
            outFile.writeAsStringSync(
              '  ${DateTime.now().toIso8601String().substring(11, 19)} '
              '${st?.phase.name} ${st?.message} '
              '${[for (final a in st?.assets ?? const []) '${a.state.name} ${((a.progress ?? 0) * 100).round()}%'].join(', ')}\n',
              mode: FileMode.append,
            );
          });
          try {
            await _meetingTranscription?.transcribeMeeting(id.trim());
          } finally {
            ticker.cancel();
          }
          outFile.writeAsStringSync(
            'retranscribe $id done in ${DateTime.now().difference(t0).inSeconds}s '
            'note=${_meetingTranscription?.lastDiarizationNote}\n',
            mode: FileMode.append,
          );
        } catch (e) {
          outFile.writeAsStringSync(
            'retranscribe $id failed: ${e.runtimeType} $e\n',
            mode: FileMode.append,
          );
        }
      }
    }
    if (!await audit.exists()) return;
    await audit.delete();
    final out = StringBuffer();
    String? before;
    while (true) {
      final page = await store.listMeetings(limit: 25, beforeId: before);
      for (final m in page.meetings) {
        var audioSec = 0.0;
        final kinds = <String>[];
        try {
          final assets = await store.listAudioAssets(m.id, limit: 25);
          for (final a in assets.assets) {
            final x = await store.inspectAudioAsset(a.id);
            final sec = x.frameCount / a.format.sampleRateHz;
            audioSec = sec > audioSec ? sec : audioSec;
            // Loudness at ten evenly spaced points, to tell silence from speech.
            final levels = <String>[];
            for (var k = 0; k < 10 && x.nextSequence > 0; k++) {
              final seq = (x.nextSequence - 1) * k ~/ 9;
              try {
                final pg = await store.readAudioChunks(
                  a.id,
                  limit: 1,
                  afterSequence: seq - 1,
                );
                final b = pg.chunks.single.bytes;
                final f32 =
                    x.format.encoding == AudioEncoding.float32LittleEndian;
                final bd = ByteData.sublistView(b);
                final step = f32 ? 4 : 2;
                var sum = 0.0;
                var n = 0;
                for (
                  var o = 0;
                  o + step <= b.length;
                  o += step * x.format.channels
                ) {
                  final v = f32
                      ? bd.getFloat32(o, Endian.little)
                      : bd.getInt16(o, Endian.little) / 32768.0;
                  sum += v * v;
                  n++;
                }
                final rms = n == 0 ? 0.0 : sqrt(sum / n);
                levels.add(
                  rms <= 1e-7
                      ? '-inf'
                      : (20 * log(rms) / ln10).toStringAsFixed(0),
                );
              } catch (_) {
                levels.add('?');
              }
            }
            kinds.add(
              '${a.sourceKind == AudioSourceKind.microphone ? 'mic' : 'sys'}:${sec.round()}s '
              '${x.state.name}${x.interruptionReason == null ? '' : ' (${x.interruptionReason})'} '
              'dB[${levels.join(' ')}]',
            );
          }
        } catch (_) {}
        final t = await store.readCurrentTranscript(m.id);
        final segs = t?.segments ?? const [];
        final speakers = <String, int>{};
        for (final s in segs) {
          speakers[s.speaker ?? '-'] = (speakers[s.speaker ?? '-'] ?? 0) + 1;
        }
        final lastEnd = segs.isEmpty ? 0 : segs.last.end.inSeconds;
        out.writeln(
          '${m.id} | ${m.startedAt.toLocal().toIso8601String().substring(0, 16)} | '
          '${m.title} | audio ${kinds.join(',')} | model ${t?.modelId} | '
          'segments ${segs.length} lastEnd ${lastEnd}s | speakers $speakers',
        );
      }
      before = page.nextBeforeId;
      if (before == null) break;
    }
    outFile.writeAsStringSync(out.toString(), mode: FileMode.append);
  }

  Future<void> _recoverUnfinishedDictations() async {
    final store = _store;
    final queue = _queue;
    if (store == null || queue == null) return;
    try {
      final audio = await store.listAudioAssets(null, limit: 10);
      final cutoff = DateTime.now().subtract(const Duration(hours: 24));
      final candidates = [
        for (final a in audio.assets)
          if (a.sourceKind == AudioSourceKind.microphone &&
              a.meetingId == null &&
              a.state == AudioRegistrationState.ready &&
              a.registeredAt.isAfter(cutoff))
            a,
      ];
      if (candidates.isEmpty) return;
      final done = <String>{};
      final page = await store.listDictationTranscripts(limit: 25);
      for (final t in page.transcripts) {
        done.add((await store.readDictationTranscript(t.id)).assetId);
      }
      for (final a in candidates.reversed) {
        if (done.contains(a.id) || queue.isDismissed(JobKind.dictation, a.id)) {
          continue;
        }
        await queue.enqueue(
          QueueJob(
            kind: JobKind.dictation,
            id: a.id,
            addedAt: a.registeredAt.toLocal(),
          ),
        );
      }
    } catch (_) {
      // Recovery is best effort; the audio stays saved either way.
    }
  }

  /// Runs one queued job. Temporary trouble (memory pressure, another step
  /// still running) asks the queue to wait; anything else marks it failed.
  Future<JobOutcome> _runQueuedJob(QueueJob job) async {
    const waiting = (
      result: JobResult.retryLater,
      message: 'Waiting for memory to free up',
      stage: null,
    );
    switch (job.kind) {
      case JobKind.meeting:
        final autopilot = _autopilot;
        if (autopilot == null || autopilot.isBusy) return waiting;
        final ok = await autopilot.run(
          meetingId: job.id,
          title: job.title.isEmpty ? 'Meeting' : job.title,
          startedAt: job.addedAt,
        );
        if (ok) return (result: JobResult.done, message: null, stage: null);
        return autopilot.lastFailureRetryable
            ? waiting
            : (
                result: JobResult.failed,
                message: autopilot.status.message,
                stage: 'transcribe',
              );
      case JobKind.dictation:
        final flow = _dictationFlow;
        final phase = flow?.state.phase;
        final idle =
            phase == DictationPhase.ready ||
            phase == DictationPhase.review ||
            phase == DictationPhase.error;
        if (flow == null || !idle) {
          return (
            result: JobResult.retryLater,
            message: 'Waiting for dictation to finish',
            stage: null,
          );
        }
        final before = flow.state;
        await flow.transcribeSavedAudio(job.id, fromQueue: true);
        final after = flow.state;
        if (identical(before, after)) return waiting;
        if (after.phase == DictationPhase.review ||
            after.phase == DictationPhase.ready) {
          _menuBar?.toast('A queued dictation is ready in Dictation');
          return (result: JobResult.done, message: null, stage: null);
        }
        final stage = after.phase == DictationPhase.saveFailed
            ? 'save'
            : 'transcribe';
        return MeetingAutopilot.looksLikeMemoryPressure(after.message)
            ? (
                result: JobResult.retryLater,
                message: after.message,
                stage: stage,
              )
            : (result: JobResult.failed, message: after.message, stage: stage);
    }
  }

  Future<void> _copyLastDictation() async {
    if (_history.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: _history.first.preview));
  }

  Future<void> _dictationAction() async {
    final flow = _dictationFlow;
    final state = _dictationState;
    if (flow == null || state == null) {
      await _openWorkspace();
      return;
    }
    switch (state.phase) {
      case DictationPhase.ready:
      case DictationPhase.review:
        await flow.start();
      case DictationPhase.error:
        if (flow.canRetryTranscription) {
          await flow.retryTranscription();
        } else {
          await flow.start();
        }
      case DictationPhase.preparing:
      case DictationPhase.recording:
      case DictationPhase.recovery:
      case DictationPhase.needsStop:
        await flow.stop();
      case DictationPhase.needsTargetCleanup:
        await flow.discardTarget();
      case DictationPhase.transcribing:
        await flow.cancelTranscription();
      case DictationPhase.saveFailed:
        await flow.retrySaveTranscript();
      case DictationPhase.needsProtectionRelease:
        await flow.retryProtectionRelease();
      case DictationPhase.saving:
      case DictationPhase.loadingSavedAudio:
      case DictationPhase.workerStopUnconfirmed:
      case DictationPhase.stopping:
        break;
    }
  }

  Future<void> _openPermissionPane(String pane) async {
    try {
      await _channel.invokeMethod<bool>('openPrivacyPane', pane);
    } on PlatformException catch (error) {
      if (mounted) {
        setState(
          () =>
              _modelError = error.message ?? 'Could not open System Settings.',
        );
      }
    } on MissingPluginException {
      if (mounted)
        setState(() => _modelError = 'System Settings is unavailable.');
    }
  }

  /// Loads the speech model, and a local summary model if one is chosen, with
  /// a tiny throwaway job once the app is up. Best effort and silent.
  Future<void> _warmUpModels() async {
    final settings = _aiSettings;
    if (settings == null ||
        !settings.warmUpModels ||
        !settings.recordingConsent) {
      return;
    }
    await Future<void>.delayed(const Duration(seconds: 4));
    final flow = _dictationFlow;
    final phase = flow?.state.phase;
    if (flow != null &&
        (phase == DictationPhase.ready || phase == DictationPhase.review)) {
      await flow.warmUp();
    }
    if (settings.provider == AiProvider.local || !settings.copilotUsable) {
      final client = settings.newClient(
        isMemoryHealthy: () => true,
        forceLocal: true,
      );
      try {
        await client.chat(
          systemPrompt: 'Reply with one word.',
          userPrompt: 'Ready?',
        );
      } catch (_) {
        // Warm-up only; a real summary reports its own errors.
      } finally {
        client.dispose();
      }
    }
  }

  /// Mirrors the Settings agreement into the native recording gate.
  Future<void> _syncConsent() async {
    final want = _aiSettings?.recordingConsent ?? false;
    for (var attempt = 0; attempt < 10; attempt++) {
      try {
        await _dictationChannel.invokeMethod<bool>('setPersonalUse', want);
        if (mounted) setState(() => _personalUse = want);
        await _refreshDictationReadiness();
        return;
      } on MissingPluginException {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      } on PlatformException {
        return;
      }
    }
  }

  Future<void> _setPersonalUse(bool enabled) async {
    if (_personalUseBusy) return;
    setState(() => _personalUseBusy = true);
    try {
      await _dictationChannel.invokeMethod<bool>('setPersonalUse', enabled);
      if (mounted) setState(() => _personalUse = enabled);
      await _refreshDictationReadiness();
    } on PlatformException catch (error) {
      if (mounted) {
        setState(
          () => _modelError = error.message ?? 'Could not change this setting.',
        );
      }
    } on MissingPluginException {
      if (mounted) {
        setState(() => _modelError = 'This setting is unavailable here.');
      }
    } finally {
      if (mounted) setState(() => _personalUseBusy = false);
    }
  }

  Future<void> _setShortcut({required bool enable}) async {
    final flow = _dictationFlow;
    if (flow == null || _changingShortcut) return;
    setState(() {
      _changingShortcut = true;
      _shortcutMessage = enable
          ? 'Registering the shortcut...'
          : 'Removing the shortcut...';
    });
    var shortcutChangeAttempted = false;
    try {
      if (enable) {
        final granted = await flow.requestInsertionPermission();
        if (!granted) {
          if (mounted) {
            setState(() {
              _shortcutMessage =
                  'Allow Voice Weave in System Settings > Privacy & Security > '
                  'Accessibility, then try enabling the shortcut again.';
            });
          }
          return;
        }
        shortcutChangeAttempted = true;
        await flow.enableDefaultMacShortcut();
      } else {
        shortcutChangeAttempted = true;
        await flow.disableMacShortcut();
      }
      if (mounted) {
        setState(() {
          _shortcutMayBeActive = enable;
          _shortcutMessage = enable
              ? 'Control-Option-Space is registered.'
              : 'The dictation shortcut is removed.';
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          if (shortcutChangeAttempted) {
            _shortcutMayBeActive = true;
          }
          _shortcutMessage = shortcutChangeAttempted
              ? '${_localError(error)} Remove the shortcut before retrying.'
              : _localError(error);
        });
      }
    } finally {
      if (mounted) setState(() => _changingShortcut = false);
    }
  }

  Future<void> _copyDictation() async {
    final text = _dictationState?.transcript;
    if (text == null) return;
    try {
      await Clipboard.setData(ClipboardData(text: text));
    } catch (_) {
      if (mounted) {
        setState(
          () => _copyError = 'Could not copy the text. Select it manually.',
        );
      }
    }
  }

  Future<void> _loadHistory({bool older = false}) async {
    final store = _store;
    if (store == null || (_historyLoading && older)) return;
    final before = older ? _historyNext : null;
    if (older && before == null) return;
    final request = ++_historyRequest;
    setState(() {
      _historyLoading = true;
      _historyMessage = null;
    });
    try {
      final page = await store.listDictationTranscripts(
        limit: 10,
        beforeId: before,
      );
      if (!mounted || request != _historyRequest) return;
      setState(() {
        // Older pages are added below the ones already shown, so the list
        // grows into the full history instead of replacing it.
        _history = older
            ? [..._history, ...page.transcripts]
            : page.transcripts;
        _historyNext = page.nextBeforeId;
        _historyMessage = page.transcripts.isEmpty
            ? 'No saved transcripts.'
            : null;
      });
      unawaited(_buildEntries());
    } catch (error) {
      if (mounted && request == _historyRequest) {
        setState(() => _historyMessage = _localError(error));
      }
    } finally {
      if (mounted && request == _historyRequest) {
        setState(() => _historyLoading = false);
      }
    }
  }

  Future<void> _openHistory(String id) async {
    final store = _store;
    if (store == null || _historyLoading) return;
    final request = ++_historyRequest;
    setState(() {
      _historyLoading = true;
      _historyMessage = null;
      _historyText = null;
    });
    try {
      final transcript = await store.readDictationTranscript(id);
      if (mounted && request == _historyRequest) {
        setState(() => _historyText = transcript.text);
      }
    } catch (error) {
      if (mounted && request == _historyRequest) {
        setState(() => _historyMessage = _localError(error));
      }
    } finally {
      if (mounted && request == _historyRequest) {
        setState(() => _historyLoading = false);
      }
    }
  }

  Future<void> _copyHistory() async {
    final text = _historyText;
    if (text == null) return;
    try {
      await Clipboard.setData(ClipboardData(text: text));
    } catch (_) {
      if (mounted) {
        setState(
          () => _historyMessage = 'Could not copy. Select the text manually.',
        );
      }
    }
  }

  Future<void> _loadAudio({bool more = false}) async {
    final store = _store;
    if (store == null || (_audioLoading && more)) return;
    final after = more ? _audioNext : null;
    if (more && after == null) return;
    final request = ++_audioRequest;
    setState(() {
      _audioLoading = true;
      _audioMessage = null;
    });
    try {
      final page = await store.listAudioAssets(null, limit: 10, afterId: after);
      if (!mounted || request != _audioRequest) return;
      setState(() {
        _savedAudio = page.assets
            .where((asset) => asset.sourceKind == AudioSourceKind.microphone)
            .toList();
        _audioNext = page.nextAfterId;
        _audioMessage = _savedAudio.isEmpty
            ? 'No microphone recordings on this page.'
            : null;
      });
    } catch (error) {
      if (mounted && request == _audioRequest) {
        setState(() => _audioMessage = _localError(error));
      }
    } finally {
      if (mounted && request == _audioRequest) {
        setState(() => _audioLoading = false);
      }
    }
  }

  bool get _canTranscribeSavedAudio {
    if (!_dictationReady || _dictationFlow == null) return false;
    return switch (_dictationState?.phase) {
      DictationPhase.ready ||
      DictationPhase.review ||
      DictationPhase.error => true,
      _ => false,
    };
  }

  String _localError(Object error) {
    if (error is StorageFailure) return error.message;
    if (error is PlatformException) {
      return error.message ?? 'The local operation could not be completed.';
    }
    return 'The local operation could not be completed.';
  }

  bool get _canChangeShortcut {
    if (_dictationFlow == null || _changingShortcut) return false;
    return switch (_dictationState?.phase) {
      DictationPhase.ready ||
      DictationPhase.review ||
      DictationPhase.error ||
      DictationPhase.needsTargetCleanup => true,
      _ => false,
    };
  }

  bool get _canChangeModel {
    if (_transcribing) return false;
    return switch (_dictationState?.phase) {
      null ||
      DictationPhase.ready ||
      DictationPhase.review ||
      DictationPhase.error ||
      DictationPhase.needsTargetCleanup => true,
      _ => false,
    };
  }

  /// Everything a UI may use, or null while the workspace is still opening.
  AppServices? _services(
    PresentationState presentation,
    PresentationCallbacks callbacks,
  ) {
    final store = _store;
    final memory = _memory;
    final settings = _aiSettings;
    final autopilot = _autopilot;
    final queue = _queue;
    final board = _commitmentsBoard;
    final capture = _meetingCapture;
    final detection = _detection;
    final personalization = _personalization;
    final preparation = _preparation;
    final calendar = _calendar;
    if (store == null ||
        memory == null ||
        settings == null ||
        autopilot == null ||
        queue == null ||
        board == null ||
        capture == null ||
        detection == null ||
        personalization == null ||
        preparation == null ||
        calendar == null) {
      return null;
    }
    final phase = _dictationState?.phase;
    return AppServices(
      store: store,
      memory: memory,
      settings: settings,
      autopilot: autopilot,
      queue: queue,
      board: board,
      capture: capture,
      detection: detection,
      personalization: personalization,
      preparation: preparation,
      calendar: calendar,
      dictation: DictationInfo(
        status: _dictationStatusLine(),
        active:
            phase == DictationPhase.recording ||
            phase == DictationPhase.preparing,
        items: [
          for (final d in _history)
            _entries.where((e) => e.id == d.id).firstOrNull ??
                (
                  id: d.id,
                  text: d.preview,
                  original: d.preview,
                  at: d.createdAt.toLocal(),
                ),
        ],
        hasMore: _historyNext != null,
        loadingMore: _historyLoading,
        onLoadMore: () => unawaited(_loadHistory(older: true)),
        onDelete: _deleteDictationById,
        onCopy: (id) => unawaited(_copyDictationById(id)),
        onToggle: () => unawaited(_dictationAction()),
      ),
      speechSettings: (_) =>
          SettingsPanel(state: presentation, callbacks: callbacks),
      toggleRecording: () => unawaited(
        capture.state.isActive
            ? capture.stop().then((_) {})
            : _recordFromMenu(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_showDeveloper) {
      final presentation = PresentationState(
        sections: {VoiceWeaveSection.dictate: _dictationSection()},
        selectedModelId: _selectedModel,
        settingsMessage: _modelError,
        shortcutMessage: _shortcutMessage,
        dictationHistory: [
          for (final item in _history)
            DictationHistoryEntry(
              id: item.id,
              label:
                  '${item.createdAt.toLocal()} · ${item.modelId}'
                  '${item.isPartial ? ' · interrupted' : ''}',
              preview: item.preview,
            ),
        ],
        historyMessage: _historyMessage,
        historyText: _historyText,
        historyLoading: _historyLoading,
        historyHasMore: _historyNext != null,
        personalUseEnabled: _personalUse,
        vocabularyReplacements:
            _dictationFlow?.vocabularyReplacementsEnabled ?? false,
        personalUseBusy: _personalUseBusy,
        privacyNote: _personalUse
            ? 'Recording terms agreed. Audio and transcripts stay on this Mac.'
            : 'Recording and transcription are off until you agree to the '
                  'recording terms in Settings > Privacy & data.',
        savedAudio: [
          for (final asset in _savedAudio)
            SavedAudioEntry(
              id: asset.id,
              label: asset.registeredAt.toLocal().toString(),
              ready: asset.state == AudioRegistrationState.ready,
            ),
        ],
        audioMessage: _audioMessage,
        audioLoading: _audioLoading,
        audioHasMore: _audioNext != null,
        canTranscribeSavedAudio: _canTranscribeSavedAudio,
        models: [
          _modelChoice('parakeet-ultra', 'Parakeet Ultra'),
          _modelChoice('whisperkit-vaani', 'WhisperKit'),
        ],
      );
      final presentationCallbacks = PresentationCallbacks(
        onSectionAction: (section) {
          if (section == VoiceWeaveSection.dictate) {
            unawaited(_dictationAction());
          }
        },
        onModelSelected: _canChangeModel ? _selectModel : null,
        onVocabularyReplacementsChanged: _dictationFlow == null
            ? null
            : (value) => setState(
                () => _dictationFlow!.setVocabularyReplacementsEnabled(value),
              ),
        onOpenPermissionSettings: (pane) =>
            unawaited(_openPermissionPane(pane)),
        onRefreshModels: _canChangeModel ? _loadModel : null,
        onEnableDefaultShortcut:
            _canChangeShortcut && _dictationReady && !_shortcutMayBeActive
            ? () => unawaited(_setShortcut(enable: true))
            : null,
        onDisableShortcut: _canChangeShortcut && _shortcutMayBeActive
            ? () => unawaited(_setShortcut(enable: false))
            : null,
        onCopyText: _dictationState?.transcript == null
            ? null
            : () => unawaited(_copyDictation()),
        onRefreshHistory: _store == null
            ? null
            : () => unawaited(_loadHistory()),
        onLoadMoreHistory: _historyNext == null
            ? null
            : () => unawaited(_loadHistory(older: true)),
        onOpenHistory: _store == null
            ? null
            : (id) => unawaited(_openHistory(id)),
        onCopyHistory: _historyText == null
            ? null
            : () => unawaited(_copyHistory()),
        onRefreshAudio: _store == null ? null : () => unawaited(_loadAudio()),
        onMoreAudio: _audioNext == null
            ? null
            : () => unawaited(_loadAudio(more: true)),
        onTranscribeAudio: _canTranscribeSavedAudio
            ? (id) => unawaited(_dictationFlow!.transcribeSavedAudio(id))
            : null,
        onOpenDevelopmentPreview:
            DevFlags.enabled && (_aiSettings?.developmentChecks ?? false)
            ? () => setState(() => _showDeveloper = true)
            : null,
      );
      final services = _services(presentation, presentationCallbacks);
      final app = services == null
          ? const Center(child: Text('Opening the workspace…'))
          : Material(
              child: StackApp(services: services, page: _debugPage),
            );
      final size = _debugSize;
      // The boundary sits above the app so screenshots include dialogs.
      return RepaintBoundary(
        key: _debugShotKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: voiceWeaveTheme(),
          home: size == null
              ? app
              : OverflowBox(
                  alignment: Alignment.topLeft,
                  minWidth: size.width,
                  maxWidth: size.width,
                  minHeight: size.height,
                  maxHeight: size.height,
                  child: app,
                ),
        ),
      );
    }
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: voiceWeaveTheme(),
      home: Scaffold(
        appBar: AppBar(
          title: const Text('Voice Weave development checks'),
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () => setState(() => _showDeveloper = false),
          ),
        ),
        body: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Development preview. Private recording and transcription are disabled.',
              ),
              Text(
                _openingWorkspace
                    ? 'Preparing local workspace...'
                    : _store != null
                    ? 'Local workspace initialized; privacy verification pending.'
                    : _workspaceError ?? 'Local workspace not opened.',
              ),
              if (!_openingWorkspace && _store == null)
                ElevatedButton(
                  onPressed: _openWorkspace,
                  child: Text(
                    _workspaceAttempted
                        ? 'Retry local workspace'
                        : 'Open local workspace',
                  ),
                ),
              Text(
                _selectedModel == 'parakeet-ultra'
                    ? 'Model: Parakeet Ultra'
                    : _selectedModel == 'whisperkit-vaani'
                    ? 'Model: WhisperKit (Vaani-selected model)'
                    : 'Model settings unavailable',
              ),
              if (_modelError != null) Text(_modelError!),
              ElevatedButton(
                onPressed: _transcribing
                    ? null
                    : () => _selectModel('parakeet-ultra'),
                child: const Text('Use Parakeet Ultra'),
              ),
              ElevatedButton(
                onPressed: _transcribing
                    ? null
                    : () => _selectModel('whisperkit-vaani'),
                child: const Text('Use WhisperKit'),
              ),
              ElevatedButton(
                onPressed: _transcribing ? null : _transcribePublicSample,
                child: Text(
                  _transcribing
                      ? 'Transcribing...'
                      : 'Transcribe a public sample',
                ),
              ),
              if (_sampleTranscript != null) Text(_sampleTranscript!),
              if (_sampleError != null) Text(_sampleError!),
              ElevatedButton(
                onPressed: () => setState(() => _showChecks = !_showChecks),
                child: Text(_showChecks ? 'Hide setup checks' : 'Setup checks'),
              ),
              if (_showChecks) ...[
                ElevatedButton(
                  onPressed: _running ? null : _runAll,
                  child: Text(
                    _running ? 'Running checks...' : 'Run non-capture checks',
                  ),
                ),
                const SizedBox(height: 8),
                ElevatedButton(
                  onPressed: () => _runCheck('requestMicPermission'),
                  child: const Text('Request microphone permission'),
                ),
                ElevatedButton(
                  onPressed: () =>
                      _runCheck('requestScreenRecordingPermission'),
                  child: const Text('Request screen and system audio access'),
                ),
                ElevatedButton(
                  onPressed: () => _runCheck('requestAccessibilityPermission'),
                  child: const Text('Request access to insert text'),
                ),
                ElevatedButton(
                  onPressed: _running
                      ? null
                      : () => _runCheck('registerHotkey'),
                  child: const Text('Register Cmd+Shift+V'),
                ),
                ElevatedButton(
                  onPressed: _running ? null : _checkSystemAudio,
                  child: const Text('Check system audio signal'),
                ),
                const Text(
                  'Screen access can reveal your screen. '
                  'Text insertion needs Accessibility access. '
                  'The audio check measures system sound without saving it.',
                ),
                const SizedBox(height: 16),
                Expanded(
                  child: ListView(
                    children: _results.entries
                        .map(
                          (e) => Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Text(
                              '${e.key}: ${jsonEncode(e.value)}',
                              style: const TextStyle(
                                fontFamily: 'Menlo',
                                fontSize: 12,
                              ),
                            ),
                          ),
                        )
                        .toList(),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  ModelChoice _modelChoice(String id, String label) {
    final present = _modelFiles[id] == true;
    const verified = true;
    return ModelChoice(
      id: id,
      label: label,
      enabled: present && verified,
      unavailableReason: !verified
          ? 'Not available yet.'
          : present
          ? null
          : 'Model files are missing or not checked yet.',
    );
  }
}

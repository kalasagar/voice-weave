import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../../core_app/telemetry.dart';

enum JobKind { meeting, dictation }

enum JobResult {
  done,

  /// A temporary condition (memory pressure, another job running). The job
  /// stays queued and is tried again, without counting as a failure.
  retryLater,
  failed,
}

/// One piece of work waiting for the speech and summary steps.
class QueueJob {
  QueueJob({
    required this.kind,
    required this.id,
    this.title = '',
    DateTime? addedAt,
    this.failed = false,
    this.message,
    this.finishedAt,
    this.stage,
  }) : addedAt = addedAt ?? DateTime.now();

  final JobKind kind;

  /// Meeting id, or the dictation's audio asset id.
  final String id;
  final String title;
  final DateTime addedAt;
  bool failed;
  String? message;

  /// Set once the job is finished (done or given up on).
  DateTime? finishedAt;

  /// The step that failed or is waiting to be retried: 'transcribe', 'clean'
  /// or 'save'. Null when nothing has gone wrong.
  String? stage;

  Map<String, Object?> toJson() => {
    'kind': kind.name,
    'id': id,
    'title': title,
    'addedAt': addedAt.toIso8601String(),
    'failed': failed,
    'message': message,
    'finishedAt': finishedAt?.toIso8601String(),
    'stage': stage,
  };

  static QueueJob? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final kind = JobKind.values.where((k) => k.name == raw['kind']);
    final id = raw['id'];
    if (kind.isEmpty || id is! String) return null;
    return QueueJob(
      kind: kind.first,
      id: id,
      title: raw['title'] is String ? raw['title'] as String : '',
      addedAt: DateTime.tryParse('${raw['addedAt']}'),
      failed: raw['failed'] == true,
      message: raw['message'] as String?,
      finishedAt: DateTime.tryParse('${raw['finishedAt']}'),
      stage: raw['stage'] as String?,
    );
  }
}

typedef JobOutcome = ({JobResult result, String? message, String? stage});

typedef JobRunner = Future<JobOutcome> Function(QueueJob job);

/// Everything that needs the speech model or a summary goes through here,
/// one job at a time in the order it arrived, so nothing is dropped when the
/// Mac is busy. Jobs are saved to disk and survive a restart. A job that
/// hits memory pressure waits and is retried; any other failure is kept,
/// marked failed, until the user retries it.
class ProcessingQueue extends ChangeNotifier {
  ProcessingQueue({
    required this.runner,
    required this.memoryNormal,
    File? file,
    this.retryDelay = const Duration(seconds: 30),
  }) : _file = file;

  final JobRunner runner;
  final Future<bool> Function() memoryNormal;
  final Duration retryDelay;
  File? _file;

  final List<QueueJob> _jobs = [];
  final List<QueueJob> _finished = [];
  final List<QueueJob> _dismissed = [];
  static const _keepFinished = 12;
  bool _pumping = false;
  bool _disposed = false;
  Timer? _wake;

  /// Jobs in the order they will run, failed ones last.
  List<QueueJob> get jobs => List.unmodifiable(_jobs);
  List<QueueJob> get waiting => [
    for (final j in _jobs)
      if (!j.failed) j,
  ];
  List<QueueJob> get failedJobs => [
    for (final j in _jobs)
      if (j.failed) j,
  ];

  /// Everything the user may want to see, newest first: running, waiting,
  /// failed and recently finished jobs.
  List<QueueJob> get recent {
    final all = [..._jobs, ..._finished];
    all.sort((a, b) => b.addedAt.compareTo(a.addedAt));
    return all;
  }

  /// True for a job that finished successfully (it is in the finished list).
  bool isDone(QueueJob job) => _finished.contains(job);

  QueueJob? get current => _current;
  QueueJob? _current;

  /// Why the queue is holding, for the status line; null when it is moving.
  String? holdReason;

  Future<File> _storage() async {
    final existing = _file;
    if (existing != null) return existing;
    final dir = await getApplicationSupportDirectory();
    // The mock-data build must never read or write the real queue.
    const mock = bool.fromEnvironment('VW_MOCK');
    return _file = File(
      '${dir.path}/VoiceWeave/processing_queue${mock ? '-mock' : ''}.json',
    );
  }

  /// Reads saved jobs and starts working through them.
  Future<void> load() async {
    try {
      final file = await _storage();
      if (await file.exists()) {
        final raw = jsonDecode(await file.readAsString());
        final pending = raw is Map ? raw['jobs'] : raw;
        if (pending is List) {
          for (final item in pending) {
            final job = QueueJob.fromJson(item);
            if (job != null && !_has(job.kind, job.id)) _jobs.add(job);
          }
        }
        if (raw is Map && raw['dismissed'] is List) {
          for (final item in raw['dismissed'] as List) {
            final job = QueueJob.fromJson(item);
            if (job != null) _dismissed.add(job);
          }
        }
        if (raw is Map && raw['finished'] is List) {
          for (final item in raw['finished'] as List) {
            final job = QueueJob.fromJson(item);
            if (job != null) _finished.add(job);
          }
        }
      }
    } catch (_) {
      // An unreadable queue file starts empty; the audio itself is kept.
    }
    notifyListeners();
    unawaited(_pump());
  }

  bool _has(JobKind kind, String id) =>
      _jobs.any((j) => j.kind == kind && j.id == id);

  /// Adds a job at the back. The same job is never queued twice.
  Future<void> enqueue(QueueJob job) async {
    if (_has(job.kind, job.id)) {
      await retry(job.kind, job.id);
      return;
    }
    _finished.removeWhere((j) => j.kind == job.kind && j.id == job.id);
    _jobs.add(job);
    await _save();
    notifyListeners();
    unawaited(_pump());
  }

  /// True when the user dismissed this recording from the queue, so start-up
  /// recovery does not put it back.
  bool isDismissed(JobKind kind, String id) =>
      _dismissed.any((j) => j.kind == kind && j.id == id);

  /// Removes a failed job from the queue. The audio is not touched.
  Future<void> dismiss(JobKind kind, String id) async {
    final job = _jobs.where((j) => j.kind == kind && j.id == id && j.failed);
    if (job.isEmpty) return;
    final found = job.first;
    _jobs.remove(found);
    _dismissed.add(found);
    await _save();
    notifyListeners();
  }

  /// Puts a dismissed job back as failed, ready to retry.
  Future<void> undismiss(JobKind kind, String id) async {
    final job = _dismissed.where((j) => j.kind == kind && j.id == id);
    if (job.isEmpty) return;
    final found = job.first;
    _dismissed.remove(found);
    if (!_has(kind, id)) _jobs.add(found..failed = true);
    await _save();
    notifyListeners();
  }

  /// Puts a failed job back in line and wakes the queue.
  Future<void> retry(JobKind kind, String id) async {
    for (final j in _jobs) {
      if (j.kind == kind && j.id == id && j.failed) {
        j
          ..failed = false
          ..message = null;
      }
    }
    await _save();
    notifyListeners();
    unawaited(_pump());
  }

  Future<void> retryAllFailed() async {
    for (final j in _jobs) {
      j
        ..failed = false
        ..message = null;
    }
    await _save();
    notifyListeners();
    unawaited(_pump());
  }

  Future<void> _save() async {
    try {
      final file = await _storage();
      await file.parent.create(recursive: true);
      await file.writeAsString(
        jsonEncode({
          'jobs': [for (final j in _jobs) j.toJson()],
          'finished': [for (final j in _finished) j.toJson()],
          'dismissed': [for (final j in _dismissed) j.toJson()],
        }),
      );
    } catch (_) {
      // The queue still works in memory for this run.
    }
  }

  Future<void> _pump() async {
    if (_pumping || _disposed) return;
    _pumping = true;
    _wake?.cancel();
    try {
      while (!_disposed) {
        final next = _jobs.where((j) => !j.failed).firstOrNull;
        if (next == null) break;
        if (!await memoryNormal()) {
          if (holdReason == null) {
            Telemetry.instance.event(
              'queue.hold',
              outcome: Telemetry.outcomeSkipped,
              meetingId: next.kind == JobKind.meeting ? next.id : null,
              labels: {'kind': next.kind.name, 'reason': 'memory_pressure'},
            );
          }
          holdReason = 'Waiting for memory to free up';
          notifyListeners();
          if (!await _sleepOrStop()) return;
          continue;
        }
        holdReason = null;
        _current = next;
        notifyListeners();
        final watch = Stopwatch()..start();
        final outcome = await runner(next);
        _current = null;
        // Failures and holds only; a job that simply finishes is not logged.
        if (outcome.result != JobResult.done) {
          Telemetry.instance.event(
            'queue.job',
            outcome: outcome.result == JobResult.failed
                ? Telemetry.outcomeFailed
                : Telemetry.outcomeSkipped,
            durationMs: watch.elapsedMilliseconds,
            meetingId: next.kind == JobKind.meeting ? next.id : null,
            labels: {
              'kind': next.kind.name,
              'stage': outcome.stage ?? next.stage,
              if (outcome.result == JobResult.retryLater)
                'reason': 'retry_later',
            },
            error: outcome.message,
            errorCode: outcome.result.name,
          );
        }
        switch (outcome.result) {
          case JobResult.done:
            _jobs.remove(next);
            next.stage = null;
            next.finishedAt = DateTime.now();
            _finished.add(next);
            _finished.sort((a, b) => b.addedAt.compareTo(a.addedAt));
            if (_finished.length > _keepFinished) {
              _finished.removeRange(_keepFinished, _finished.length);
            }
          case JobResult.failed:
            next
              ..failed = true
              ..stage = outcome.stage ?? next.stage
              ..message = outcome.message;
            // Failed jobs go to the back so they never block the rest.
            _jobs
              ..remove(next)
              ..add(next);
          case JobResult.retryLater:
            next.stage = outcome.stage ?? next.stage;
            holdReason = outcome.message ?? 'Waiting to try again';
            notifyListeners();
            await _save();
            if (!await _sleepOrStop()) return;
            continue;
        }
        holdReason = null;
        await _save();
        notifyListeners();
      }
    } finally {
      _pumping = false;
      _current = null;
      if (!_disposed) notifyListeners();
    }
  }

  /// Waits [retryDelay] before the next try. Returns false when disposed.
  Future<bool> _sleepOrStop() async {
    final done = Completer<void>();
    _wake = Timer(retryDelay, done.complete);
    await done.future;
    return !_disposed;
  }

  @override
  void dispose() {
    _disposed = true;
    _wake?.cancel();
    super.dispose();
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Reasons a local-model request did not produce a usable result.
enum LocalModelFailureKind {
  /// The configured host is not a loopback address.
  notLoopback,

  /// The endpoint could not be reached at all.
  unavailable,

  /// Another request is already in flight; at most one is allowed at a time.
  busy,

  /// The readiness predicate reported memory pressure is not normal.
  memoryPressure,

  /// The request did not complete within the configured timeout.
  timeout,

  /// The endpoint responded, but not with a usable chat response.
  badResponse,

  /// The caller cancelled the request before it completed.
  cancelled,
}

/// A typed failure from the local model client. Never includes meeting or
/// transcript content; messages are fixed, human-readable strings only.
class LocalModelFailure implements Exception {
  const LocalModelFailure(this.kind, this.message);

  final LocalModelFailureKind kind;
  final String message;

  @override
  String toString() => 'LocalModelFailure(${kind.name}): $message';
}

/// Cooperative cancellation token for one in-flight request.
class LocalModelCancellation {
  void Function()? _onCancel;
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  /// Registers the single cleanup callback for an in-flight request.
  void listen(void Function() callback) {
    _onCancel = callback;
    if (_cancelled) callback();
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _onCancel?.call();
  }
}

/// A raw HTTP response as seen by [LocalModelHttpClient].
class LocalModelHttpResponse {
  const LocalModelHttpResponse({required this.statusCode, required this.body});

  final int statusCode;
  final String body;
}

/// Minimal transport abstraction so tests can inject a fake transport
/// without adding an HTTP package dependency to this layer.
abstract class LocalModelHttpClient {
  Future<LocalModelHttpResponse> post(
    Uri uri,
    Map<String, Object?> body, {
    required Duration timeout,
    LocalModelCancellation? cancellation,
  });

  void close();
}

/// Default transport built on `dart:io`'s [HttpClient].
class IoLocalModelHttpClient implements LocalModelHttpClient {
  IoLocalModelHttpClient() : _client = HttpClient();

  final HttpClient _client;

  @override
  Future<LocalModelHttpResponse> post(
    Uri uri,
    Map<String, Object?> body, {
    required Duration timeout,
    LocalModelCancellation? cancellation,
  }) {
    final completer = Completer<LocalModelHttpResponse>();
    HttpClientRequest? activeRequest;

    void failOnce(LocalModelFailure failure) {
      if (!completer.isCompleted) {
        activeRequest?.abort();
        completer.completeError(failure);
      }
    }

    final timer = Timer(
      timeout,
      () => failOnce(
        const LocalModelFailure(
          LocalModelFailureKind.timeout,
          'The local model did not respond in time.',
        ),
      ),
    );
    cancellation?._onCancel = () => failOnce(
      const LocalModelFailure(
        LocalModelFailureKind.cancelled,
        'The request was cancelled.',
      ),
    );

    Future<void> run() async {
      try {
        if (cancellation?.isCancelled ?? false) {
          failOnce(
            const LocalModelFailure(
              LocalModelFailureKind.cancelled,
              'The request was cancelled.',
            ),
          );
          return;
        }
        final request = await _client.postUrl(uri);
        activeRequest = request;
        if (cancellation?.isCancelled ?? false) {
          request.abort();
          return;
        }
        request.headers.contentType = ContentType.json;
        final encoded = utf8.encode(jsonEncode(body));
        request.headers.contentLength = encoded.length;
        request.add(encoded);
        final response = await request.close();
        final text = await utf8.decoder.bind(response).join();
        if (!completer.isCompleted) {
          completer.complete(
            LocalModelHttpResponse(statusCode: response.statusCode, body: text),
          );
        }
      } catch (error) {
        if (error is LocalModelFailure) {
          failOnce(error);
        } else {
          failOnce(
            const LocalModelFailure(
              LocalModelFailureKind.unavailable,
              'Could not reach the local model endpoint.',
            ),
          );
        }
      } finally {
        timer.cancel();
      }
    }

    unawaited(run());
    return completer.future;
  }

  @override
  void close() => _client.close(force: true);
}

/// Best-effort default readiness check approximating macOS memory
/// availability from `vm_stat` and `sysctl hw.memsize`.
///
/// This is a heuristic, not the real `dispatch_source` memory-pressure
/// signal, and its 10% threshold is arbitrary [needs data: calibrate against
/// real memory-pressure levels]. It fails closed (returns false, refusing
/// requests) whenever the check itself cannot be completed. Callers that
/// have the real macOS memory-pressure signal available should inject their
/// own predicate instead of relying on this default.
bool defaultMemoryReadinessCheck() {
  try {
    final memsize = Process.runSync('sysctl', ['-n', 'hw.memsize']);
    final vmStat = Process.runSync('vm_stat', const []);
    if (memsize.exitCode != 0 || vmStat.exitCode != 0) return false;
    final totalBytes = int.tryParse((memsize.stdout as String).trim());
    if (totalBytes == null || totalBytes <= 0) return false;
    final lines = (vmStat.stdout as String).split('\n');
    final pageSizeMatch = RegExp(r'page size of (\d+) bytes')
        .firstMatch(lines.isEmpty ? '' : lines.first);
    final pageSize = pageSizeMatch != null
        ? int.parse(pageSizeMatch.group(1)!)
        : 4096;
    int pagesFor(String label) {
      final line = lines.firstWhere(
        (l) => l.trim().startsWith(label),
        orElse: () => '',
      );
      final match = RegExp(r'(\d+)\.?$').firstMatch(line.trim());
      return match == null ? 0 : int.parse(match.group(1)!);
    }

    final free = pagesFor('Pages free:');
    final inactive = pagesFor('Pages inactive:');
    final speculative = pagesFor('Pages speculative:');
    final availableBytes = (free + inactive + speculative) * pageSize;
    return availableBytes / totalBytes >= 0.10;
  } catch (_) {
    return false;
  }
}

/// Configuration for one local model endpoint and model selection.
///
/// The model is always chosen explicitly by [modelId]; this client never
/// substitutes a different installed model if the configured one is
/// unavailable.
class LocalModelConfig {
  const LocalModelConfig({
    required this.host,
    required this.modelId,
    this.port = 11434,
    this.requestTimeout = const Duration(seconds: 180),
    this.maxOutputChars = 8000,
  });

  final String host;
  final int port;
  final String modelId;
  final Duration requestTimeout;

  /// Bounds how much of the model's output text is used; the remainder is
  /// discarded rather than silently expanding memory or storage use.
  final int maxOutputChars;

  bool get isLoopbackHost =>
      host == '127.0.0.1' || host == 'localhost' || host == '::1';

  Uri get chatUri =>
      Uri(scheme: 'http', host: host, port: port, path: '/api/chat');
}

/// A successful chat completion from the local model.
class LocalModelChatResult {
  const LocalModelChatResult({
    required this.content,
    required this.modelId,
    required this.outputTruncated,
  });

  final String content;
  final String modelId;
  final bool outputTruncated;
}

/// Anything that can answer one system+user prompt with text; the verifier
/// downstream treats every provider's output as untrusted.
abstract class ChatModelClient {
  Future<LocalModelChatResult> chat({
    required String systemPrompt,
    required String userPrompt,
    LocalModelCancellation? cancellation,
  });

  void dispose();
}

/// Loopback-only client for an Ollama-compatible `/api/chat` endpoint.
///
/// Fails closed: refuses to construct against a non-loopback host, refuses a
/// second concurrent request, and refuses to send when the readiness
/// predicate reports memory pressure is not normal.
class LocalModelClient implements ChatModelClient {
  LocalModelClient({
    required this.config,
    LocalModelHttpClient? httpClient,
    bool Function()? isMemoryHealthy,
  }) : _httpClient = httpClient ?? IoLocalModelHttpClient(),
       _isMemoryHealthy = isMemoryHealthy ?? defaultMemoryReadinessCheck {
    if (!config.isLoopbackHost) {
      throw const LocalModelFailure(
        LocalModelFailureKind.notLoopback,
        'The local model host must be 127.0.0.1, localhost or ::1.',
      );
    }
  }

  final LocalModelConfig config;
  final LocalModelHttpClient _httpClient;
  final bool Function() _isMemoryHealthy;
  bool _inFlight = false;

  @override
  Future<LocalModelChatResult> chat({
    required String systemPrompt,
    required String userPrompt,
    LocalModelCancellation? cancellation,
  }) async {
    if (!config.isLoopbackHost) {
      throw const LocalModelFailure(
        LocalModelFailureKind.notLoopback,
        'The local model host must be 127.0.0.1, localhost or ::1.',
      );
    }
    if (_inFlight) {
      throw const LocalModelFailure(
        LocalModelFailureKind.busy,
        'Another local-model request is already in flight.',
      );
    }
    if (!_isMemoryHealthy()) {
      throw const LocalModelFailure(
        LocalModelFailureKind.memoryPressure,
        'Memory pressure is not normal; refusing the request.',
      );
    }
    _inFlight = true;
    try {
      final response = await _httpClient.post(
        config.chatUri,
        {
          'model': config.modelId,
          'stream': false,
          // Release the model's memory right after answering so it cannot keep the Mac under pressure.
          'keep_alive': 0,
          // Qwen3 models reason at length by default, which exceeds the request timeout.
          if (config.modelId.startsWith('qwen3')) 'think': false,
          'messages': [
            {'role': 'system', 'content': systemPrompt},
            {'role': 'user', 'content': userPrompt},
          ],
        },
        timeout: config.requestTimeout,
        cancellation: cancellation,
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw const LocalModelFailure(
          LocalModelFailureKind.badResponse,
          'The local model returned an error status.',
        );
      }
      Map<String, Object?> decoded;
      try {
        final parsed = jsonDecode(response.body);
        if (parsed is! Map<String, Object?>) {
          throw const FormatException();
        }
        decoded = parsed;
      } catch (_) {
        throw const LocalModelFailure(
          LocalModelFailureKind.badResponse,
          'The local model response was not valid JSON.',
        );
      }
      final message = decoded['message'];
      if (message is! Map ||
          message['content'] is! String ||
          decoded['model'] != config.modelId) {
        throw const LocalModelFailure(
          LocalModelFailureKind.badResponse,
          'The local model response had an unexpected shape.',
        );
      }
      var content = message['content'] as String;
      final truncated = content.length > config.maxOutputChars;
      if (truncated) {
        content = content.substring(0, config.maxOutputChars);
      }
      return LocalModelChatResult(
        content: content,
        modelId: config.modelId,
        outputTruncated: truncated,
      );
    } on LocalModelFailure {
      rethrow;
    } catch (_) {
      throw const LocalModelFailure(
        LocalModelFailureKind.unavailable,
        'Could not reach the local model endpoint.',
      );
    } finally {
      _inFlight = false;
    }
  }

  @override
  void dispose() => _httpClient.close();
}

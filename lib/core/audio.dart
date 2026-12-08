import 'dart:typed_data';

/// Current per-chunk memory bound; native writers use the same value.
const maxPcmChunkBytes = 256 * 1024;

enum AudioEncoding {
  signed16LittleEndian(2),
  float32LittleEndian(4);

  const AudioEncoding(this.bytesPerSample);
  final int bytesPerSample;
}

class AudioFormat {
  const AudioFormat({
    required this.encoding,
    required this.sampleRateHz,
    required this.channels,
    required this.interleaved,
  });

  final AudioEncoding encoding;
  final int sampleRateHz;
  final int channels;

  /// For planar audio, each chunk stores complete channel planes in order.
  final bool interleaved;
}

enum AudioAssetState { recording, complete, interrupted }

enum AudioRegistrationState { pending, ready }

abstract final class AudioSourceKind {
  static const microphone = 'microphone';
  static const selectedProcessOutput = 'selectedProcessOutput';
}

class AudioAssetRegistration {
  const AudioAssetRegistration({
    required this.id,
    required this.meetingId,
    required this.sourceKind,
    required this.format,
    required this.registeredAt,
    required this.state,
    this.sourceLabel,
  });

  final String id;
  final String? meetingId;
  final String sourceKind;
  final String? sourceLabel;
  final AudioFormat format;
  final DateTime registeredAt;
  final AudioRegistrationState state;
}

class AudioAssetRegistrationPage {
  const AudioAssetRegistrationPage({
    required this.assets,
    required this.nextAfterId,
  });

  final List<AudioAssetRegistration> assets;
  final String? nextAfterId;
}

class AudioAsset {
  const AudioAsset({
    required this.id,
    required this.meetingId,
    required this.sourceKind,
    required this.format,
    required this.registeredAt,
    required this.registrationState,
    required this.state,
    required this.nextSequence,
    required this.frameCount,
    this.sourceLabel,
    this.interruptionReason,
  });

  final String id;
  final String? meetingId;
  final String sourceKind;
  final String? sourceLabel;
  final AudioFormat format;
  final DateTime registeredAt;
  final AudioRegistrationState registrationState;
  final AudioAssetState state;
  final int nextSequence;
  final int frameCount;
  final String? interruptionReason;
}

class AudioChunk {
  const AudioChunk({
    required this.sequence,
    required this.startFrame,
    required this.frames,
    required this.bytes,
  });

  final int sequence;

  /// Frame offset from the beginning of this asset, not the current page.
  final int startFrame;
  final int frames;
  final Uint8List bytes;
}

class AudioChunkPage {
  const AudioChunkPage({
    required this.asset,
    required this.chunks,
    required this.nextAfterSequence,
  });

  final AudioAsset asset;
  final List<AudioChunk> chunks;
  final int? nextAfterSequence;
}

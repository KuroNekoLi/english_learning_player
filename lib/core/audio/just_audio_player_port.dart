import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart' as ja;

import 'audio_engine.dart';
import 'audio_player_port.dart';

final class JustAudioPlayerPort
    implements AudioPlayerPort, RangeAudioPlayerPort {
  JustAudioPlayerPort({ja.AudioPlayer? player})
    : _player =
          player ??
          ja.AudioPlayer(
            handleInterruptions: false,
            audioLoadConfiguration: playbackLoadConfiguration,
          ) {
    _errorSubscription = _player.errorStream.listen(
      _errors.add,
      onError: _errors.add,
    );
    _sessionBinding = _bindAudioSession();
    _prefetchProgress = _player.positionStream.listen((position) {
      _gateway?.playbackProgress(
        _absolute(position).inMilliseconds,
        bufferedPosition.inMilliseconds,
      );
    });
  }

  // Keep ExoPlayer's forward-buffer defaults; retain recent decoded-source
  // samples for backward seeks. Darwin and Web retain their native policies.
  @visibleForTesting
  static const playbackLoadConfiguration = ja.AudioLoadConfiguration(
    androidLoadControl: ja.AndroidLoadControl(
      backBufferDuration: Duration(seconds: 30),
    ),
  );

  final ja.AudioPlayer _player;
  final StreamController<Object> _errors = StreamController<Object>.broadcast();
  final StreamController<AudioPortInterruption> _interruptionEvents =
      StreamController<AudioPortInterruption>.broadcast();
  late final StreamSubscription<ja.PlayerException> _errorSubscription;
  late final Future<void> _sessionBinding;
  final List<StreamSubscription<dynamic>> _sessionSubscriptions = [];
  bool _disposed = false;
  LoopbackByteSource? _gateway;
  TimeRange? _clip;
  bool _clipRebuildFailed = false;
  late final StreamSubscription<Duration> _prefetchProgress;
  Duration _absolute(Duration value) =>
      value + Duration(milliseconds: _clip?.startMs ?? 0);

  @override
  Stream<Duration> get positionStream => _player.positionStream.map(_absolute);
  @override
  Stream<Duration?> get durationStream => _player.durationStream;
  @override
  Stream<Duration> get bufferedPositionStream =>
      _player.bufferedPositionStream.map(_absolute);
  @override
  Stream<bool> get playingStream => _player.playingStream;
  @override
  Stream<double> get speedStream => _player.speedStream;
  @override
  Stream<AudioPortProcessingState> get processingStateStream =>
      _player.processingStateStream.map(_mapProcessingState);
  @override
  Stream<Object> get errors => _errors.stream;
  @override
  Stream<AudioPortInterruption> get interruptions => _interruptionEvents.stream;

  @override
  Duration get position => _absolute(_player.position);
  @override
  Duration? get duration => _player.duration;
  @override
  Duration get bufferedPosition => _absolute(_player.bufferedPosition);
  @override
  bool get playing => _player.playing;
  @override
  double get speed => _player.speed;
  @override
  AudioPortProcessingState get processingState =>
      _mapProcessingState(_player.processingState);

  @override
  Future<Duration?> load(Uri uri) {
    _gateway?.playbackPlaying(false);
    _gateway = null;
    _clip = null;
    _clipRebuildFailed = false;
    if (uri.scheme == 'asset' &&
        uri.host.isEmpty &&
        RegExp(
          r'^/assets/newsroom/edition/[a-f0-9]{20}/[0-9]+-(?:[0-9]+\.wav|[0-9a-f]{16}\.m4a)$',
        ).hasMatch(uri.path)) {
      return _player.setAsset(uri.path.substring(1));
    }
    if (uri.scheme == 'file') return _player.setFilePath(uri.toFilePath());
    if (uri.scheme == 'https' || uri.scheme == 'http') {
      return _player.setUrl(uri.toString());
    }
    if (uri.scheme == 'blob') return _player.setUrl(uri.toString());
    throw const AudioEngineException(AudioFailure.unsupportedFormat);
  }

  @override
  Future<Duration?> loadRange(MediaByteSource source) async {
    if (kIsWeb) {
      throw const AudioEngineException(AudioFailure.unsupportedFormat);
    }
    try {
      _clip = null;
      _clipRebuildFailed = false;
      _gateway?.playbackPlaying(false);
      _gateway = source is LoopbackByteSource ? source : null;
      final gateway = _gateway;
      if (gateway != null) {
        gateway.playbackSpeed(_player.speed);
        gateway.playbackDiscontinuity();
        final duration = await _player.setAudioSource(
          ja.ProgressiveAudioSource(gateway.playbackUri),
        );
        gateway.configureDuration(duration);
        return duration;
      }
      return await _player.setAudioSource(CacheStreamAudioSource(source));
    } catch (_) {
      // The plugin maps proxy failures to PlayerException. The byte source
      // decides whether the observed failure permits a direct fallback.
      final uri = await source.fallbackUri();
      if (uri == null) rethrow;
      await _player.stop();
      await _player.clearAudioSources();
      return load(uri);
    }
  }

  @override
  Future<void> play() async {
    if (_disposed) return;
    await _sessionBinding;
    _gateway?.playbackPlaying(true);
    unawaited(
      _player.play().catchError((Object error) {
        if (!_errors.isClosed) _errors.add(error);
      }),
    );
  }

  @override
  Future<void> pause() {
    _gateway?.playbackPlaying(false);
    return _player.pause();
  }

  @override
  Future<void> stop() {
    _gateway?.playbackPlaying(false);
    return _player.stop();
  }

  @override
  Future<void> clearSource() async {
    _gateway?.playbackPlaying(false);
    await _player.clearAudioSources();
    _gateway = null;
    _clip = null;
  }

  @override
  Future<void> seekTo(int positionMs) {
    _gateway?.playbackSeek(
      position.inMilliseconds,
      positionMs,
      bufferedPosition.inMilliseconds,
    );
    final relative = positionMs - (_clip?.startMs ?? 0);
    return _player.seek(Duration(milliseconds: relative < 0 ? 0 : relative));
  }

  @override
  Future<void> setSpeed(double speed) async {
    await _player.setSpeed(speed);
    _gateway?.playbackSpeed(speed);
  }

  @override
  Future<void> setClip(TimeRange? range) async {
    // Web keeps the complete source; the adapter enforces loop boundaries
    // from absolute playback positions instead of the browser clip backend.
    if (kIsWeb) return;
    // Clearing a clip before the first load is already satisfied.
    if (range == null && _player.audioSource == null) return;
    final gateway = _gateway;
    if (gateway != null) {
      if (range == null && _clip == null && !_clipRebuildFailed) return;
      final previousPosition = position;
      final previousBuffered = bufferedPosition;
      final previous = _clip;
      // Detach the old decoder before revoking its HTTP capability. A new
      // playlist entry owns its own URI generation, even for the same bytes.
      await _player.stop();
      await _player.clearAudioSources();
      gateway.playbackSeek(
        previousPosition.inMilliseconds,
        range?.startMs ?? previousPosition.inMilliseconds,
        previousBuffered.inMilliseconds,
      );
      gateway.playbackClip(range);
      final uri = await gateway.rebuildPlaybackUri();
      final child = ja.ProgressiveAudioSource(uri);
      _clip = range;
      try {
        await _player.setAudioSource(
          range == null
              ? child
              : ja.ClippingAudioSource(
                  child: child,
                  start: Duration(milliseconds: range.startMs),
                  end: Duration(milliseconds: range.endMs),
                ),
          initialPosition: range == null ? previousPosition : Duration.zero,
        );
        _clipRebuildFailed = false;
      } catch (_) {
        _clipRebuildFailed = true;
        _clip = previous;
        rethrow;
      }
      return;
    }
    final previous = _clip;
    // Native just_audio reports clip-relative time; the port exposes the
    // original media timeline to subtitles, seeks and system controls.
    _clip = range;
    try {
      await _player.setClip(
        start: range == null ? null : Duration(milliseconds: range.startMs),
        end: range == null ? null : Duration(milliseconds: range.endMs),
      );
    } catch (_) {
      _clip = previous;
      rethrow;
    }
  }

  @override
  Future<void> setLoopEnabled(bool enabled) => _player.setLoopMode(
    enabled && !kIsWeb ? ja.LoopMode.one : ja.LoopMode.off,
  );

  Future<void> _bindAudioSession() async {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.android &&
            defaultTargetPlatform != TargetPlatform.iOS)) {
      return;
    }
    try {
      final session = await AudioSession.instance;
      await session.configure(AudioSessionConfiguration.speech());
      _sessionSubscriptions.add(
        session.interruptionEventStream.listen((event) {
          if (event.begin) {
            _interruptionEvents.add(AudioPortInterruption.began);
          } else if (!event.begin) {
            _interruptionEvents.add(AudioPortInterruption.ended);
          }
        }),
      );
      _sessionSubscriptions.add(
        session.becomingNoisyEventStream.listen(
          (_) =>
              _interruptionEvents.add(AudioPortInterruption.outputBecameNoisy),
        ),
      );
    } catch (error) {
      if (!_errors.isClosed) _errors.add(error);
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _gateway?.playbackPlaying(false);
    await _sessionBinding;
    await Future.wait([
      _errorSubscription.cancel(),
      _prefetchProgress.cancel(),
      for (final subscription in _sessionSubscriptions) subscription.cancel(),
    ]);
    await _player.dispose();
    await _errors.close();
    await _interruptionEvents.close();
  }

  AudioPortProcessingState _mapProcessingState(ja.ProcessingState state) =>
      switch (state) {
        ja.ProcessingState.idle => AudioPortProcessingState.idle,
        ja.ProcessingState.loading => AudioPortProcessingState.loading,
        ja.ProcessingState.buffering => AudioPortProcessingState.buffering,
        ja.ProcessingState.ready => AudioPortProcessingState.ready,
        ja.ProcessingState.completed => AudioPortProcessingState.completed,
      };
}

/// just_audio uses its IPv4 loopback proxy for native StreamAudioSource.
// Experimental API is isolated here and gated off by default.
// ignore: experimental_member_use
final class CacheStreamAudioSource extends ja.StreamAudioSource {
  CacheStreamAudioSource(this.source);
  final MediaByteSource source;

  @override
  // ignore: experimental_member_use
  Future<ja.StreamAudioResponse> request([int? start, int? end]) async {
    final first = start ?? 0;
    final last = end ?? source.byteLength;
    if (first < 0 ||
        first >= source.byteLength ||
        last <= first ||
        last > source.byteLength) {
      throw RangeError('Invalid media range');
    }
    final partial = start != null || end != null;
    // Resolve the first chunk before returning headers. Unsupported Range or
    // authorization errors now reach just_audio's request error path.
    final iterator = StreamIterator<List<int>>(source.read(first, last));
    try {
      if (!await iterator.moveNext()) {
        throw StateError('Empty media range');
      }
    } catch (_) {
      await iterator.cancel();
      rethrow;
    }
    Stream<List<int>> body() async* {
      try {
        do {
          await source.validate();
          yield iterator.current;
        } while (await iterator.moveNext());
      } finally {
        await iterator.cancel();
      }
    }

    // ignore: experimental_member_use
    return ja.StreamAudioResponse(
      sourceLength: partial ? source.byteLength : null,
      contentLength: last - first,
      offset: partial ? first : null,
      stream: body(),
      contentType: source.contentType,
    );
  }
}

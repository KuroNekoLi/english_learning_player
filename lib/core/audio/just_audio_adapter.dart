import 'dart:async';

import 'package:flutter/foundation.dart' show kDebugMode, kIsWeb;

import '../diagnostics/playback_diagnostics.dart';

import 'audio_engine.dart';
import 'audio_player_port.dart';
import 'just_audio_player_port.dart';
import 'sentence_loop_playback.dart';

final class JustAudioAdapter implements AudioEngine {
  JustAudioAdapter({AudioPlayerPort? player})
    : _player = player ?? JustAudioPlayerPort() {
    _snapshot = _buildSnapshot();
    _subscriptions
      ..add(_player.positionStream.listen(_onPosition, onError: _onStreamError))
      ..add(_player.durationStream.listen(_onDuration, onError: _onStreamError))
      ..add(
        _player.bufferedPositionStream.listen(
          _onBufferedPosition,
          onError: _onStreamError,
        ),
      )
      ..add(_player.playingStream.listen(_onPlaying, onError: _onStreamError))
      ..add(_player.speedStream.listen(_onSpeed, onError: _onStreamError))
      ..add(
        _player.processingStateStream.listen(
          _onProcessingState,
          onError: _onStreamError,
        ),
      )
      ..add(_player.errors.listen(_onBackendError, onError: _onStreamError))
      ..add(_player.interruptions.listen(_onInterruption));
  }

  final AudioPlayerPort _player;
  late final _sentenceLoop = SentenceLoopPlayback(_player);
  final StreamController<PlaybackSnapshot> _events =
      StreamController<PlaybackSnapshot>.broadcast(sync: true);
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  Future<void> _operationTail = Future<void>.value();

  late PlaybackSnapshot _snapshot;
  String? _materialId;
  int _positionMs = 0;
  int? _sourceDurationMs;
  int? _bufferedMs;
  bool _playing = false;
  double _speed = 1;
  AudioProcessingState _processingState = AudioProcessingState.idle;
  TimeRange? _loopRange;
  AudioEngineException? _error;
  int _loadGeneration = 0;
  bool _loading = false;
  bool _configuringLoop = false;
  bool _webLoopRewindPending = false;
  bool _disposed = false;
  MediaSource? _loadedSource;

  @override
  PlaybackSnapshot get snapshot => _snapshot;

  @override
  Stream<PlaybackSnapshot> get snapshots => Stream.multi((controller) {
    controller.add(_snapshot);
    final subscription = _events.stream.listen(
      controller.add,
      onError: controller.addError,
      onDone: controller.close,
    );
    controller.onCancel = subscription.cancel;
  });

  @override
  Future<void> load(MediaSource source) {
    _ensureUsable();
    final generation = ++_loadGeneration;
    _loading = true;
    _materialId = source.materialId;
    if (kDebugMode) {
      PlaybackDiagnostics.source(
        source.materialId,
        source.rangeSource is LoopbackByteSource
            ? 'native_range_cache'
            : source.rangeSource != null
            ? 'range_source'
            : switch (source.uri.scheme) {
                'file' => 'local_file',
                'blob' => 'web_blob',
                'http' || 'https' => 'remote_http',
                _ => 'other',
              },
      );
    }
    _positionMs = 0;
    _sourceDurationMs = null;
    _bufferedMs = null;
    _playing = false;
    _processingState = AudioProcessingState.loading;
    _loopRange = null;
    _error = null;
    _publish();

    var sourceReleased = false;
    Future<void> releaseSource() async {
      if (sourceReleased) return;
      sourceReleased = true;
      await source.release?.call();
    }

    return _enqueue(() async {
      if (generation != _loadGeneration) {
        await releaseSource();
        _throwSuperseded();
      }
      try {
        await _player.pause();
        // just_audio_web caches the platform playlist by source ID. A new
        // Dart URI alone does not guarantee replacement of its old decoder.
        // Detach before loading; keep the previous byte lease until detached.
        if (_loadedSource != null) {
          await _player.stop();
          await _player.clearSource();
        }
        await _sentenceLoop.clearClip();
        if (generation != _loadGeneration) _throwSuperseded();
        final port = _player;
        final range = source.rangeSource;
        final duration = range == null
            ? await port.load(source.uri)
            : port is RangeAudioPlayerPort
            ? await (port as RangeAudioPlayerPort).loadRange(range)
            : throw const AudioEngineException(AudioFailure.unsupportedFormat);
        if (generation != _loadGeneration) {
          await _player.stop();
          await _player.clearSource();
          await releaseSource();
          _throwSuperseded();
        }
        final previous = _loadedSource;
        _loadedSource = source;
        if (previous?.release != null && !identical(previous, source)) {
          await previous!.release!.call();
        }
        if (generation != _loadGeneration) _throwSuperseded();
        _sourceDurationMs =
            _durationInMs(duration) ?? _durationInMs(_player.duration);
        _positionMs = _clampPosition(_durationInMs(_player.position) ?? 0);
        _bufferedMs = _durationInMs(_player.bufferedPosition);
        _playing = _player.playing;
        _processingState = _mapProcessingState(_player.processingState);
        if (_processingState == AudioProcessingState.idle ||
            _processingState == AudioProcessingState.loading) {
          _processingState = AudioProcessingState.ready;
        }
        _loading = false;
        _error = null;
        _publish();
      } catch (error) {
        // A failed replacement must not leave a playable previous decoder,
        // including ordinary HTTP/blob sources. Release references only after
        // successful detachment; if cleanup fails, retain the old lease and
        // keep playback commands fenced rather than revoking an active URI.
        try {
          await _player.stop();
          await _player.clearSource();
          final previous = _loadedSource;
          _loadedSource = null;
          try {
            await releaseSource();
          } finally {
            if (!identical(previous, source)) {
              await previous?.release?.call();
            }
          }
        } catch (_) {
          // Preserve the original load failure for the caller.
        }
        if (generation != _loadGeneration) _throwSuperseded();
        _loading = false;
        _playing = false;
        _processingState = AudioProcessingState.error;
        _error = _mapFailure(error, loadingSource: true);
        _publish();
        throw _error!;
      }
    });
  }

  @override
  Future<void> play() {
    _ensureUsable();
    return _enqueue(() async {
      _requireSource();
      if (_processingState == AudioProcessingState.completed) {
        await _player.seekTo(_loopRange?.startMs ?? 0);
        _positionMs = _loopRange?.startMs ?? 0;
      }
      await _player.play();
      _playing = true;
      _error = null;
      if (_processingState == AudioProcessingState.completed ||
          _processingState == AudioProcessingState.idle) {
        _processingState = AudioProcessingState.ready;
      }
      _publish();
    });
  }

  @override
  Future<void> pause() {
    _ensureUsable();
    return _enqueue(() async {
      await _player.pause();
      _playing = false;
      _publish();
    });
  }

  @override
  Future<void> stop() {
    _ensureUsable();
    return _enqueue(() async {
      if (_loopRange != null) await _clearLoopInternal();
      await _player.stop();
      if (_materialId != null) await _player.seekTo(0);
      _playing = false;
      _positionMs = 0;
      _bufferedMs = _bufferedMs == null ? null : 0;
      _processingState = _materialId == null
          ? AudioProcessingState.idle
          : AudioProcessingState.ready;
      _publish();
    });
  }

  @override
  Future<void> unload() {
    _ensureUsable();
    final generation = ++_loadGeneration;
    _loading = true;
    _materialId = null;
    return _enqueue(() async {
      try {
        await _player.stop();
        await _player.clearSource();
        final previous = _loadedSource;
        _loadedSource = null;
        await previous?.release?.call();
      } finally {
        if (generation == _loadGeneration) {
          _loading = false;
          _positionMs = 0;
          _sourceDurationMs = null;
          _bufferedMs = null;
          _playing = false;
          _processingState = AudioProcessingState.idle;
          _loopRange = null;
          _error = null;
          _publish();
        }
      }
    });
  }

  @override
  Future<void> seekTo(Duration position) {
    _ensureUsable();
    return _enqueue(() async {
      _requireSource();
      final target = _clampPosition(position.inMilliseconds);
      final loop = _loopRange;
      if (loop != null && (target < loop.startMs || target >= loop.endMs)) {
        await _clearLoopInternal();
      }
      if (kDebugMode) {
        PlaybackDiagnostics.eventFor(_materialId, 'adapter_seek_start', {
          'targetMs': target,
          'fromMs': _positionMs,
          'bufferedMs': _bufferedMs,
          'backendState': _player.processingState.name,
        });
      }
      await _player.seekTo(target);
      if (kDebugMode) {
        PlaybackDiagnostics.eventFor(_materialId, 'adapter_seek_done', {
          'targetMs': target,
          'actualMs': _player.position.inMilliseconds,
          'backendState': _player.processingState.name,
        });
      }
      _positionMs = target;
      // A backend (notably Web) can retain its terminal state after a
      // successful backward seek. The explicit target must win; otherwise
      // play() rewinds to zero and a preview observes a false completion.
      final effectiveEnd = _loopRange?.endMs ?? _sourceDurationMs;
      if (_processingState == AudioProcessingState.completed &&
          (effectiveEnd == null || target < effectiveEnd)) {
        final backend = _mapProcessingState(_player.processingState);
        _processingState = backend == AudioProcessingState.completed
            ? AudioProcessingState.ready
            : backend;
      }
      _publish();
    });
  }

  @override
  Future<void> setSpeed(double speed) {
    _ensureUsable();
    if (!speed.isFinite || speed < 0.5 || speed > 2.0) {
      throw ArgumentError.value(
        speed,
        'speed',
        'Expected a value in [0.5, 2.0].',
      );
    }
    return _enqueue(() async {
      await _player.setSpeed(speed);
      _speed = speed;
      _publish();
    });
  }

  @override
  Future<void> setSentenceLoop(TimeRange? range) {
    _ensureUsable();
    return _enqueue(() async {
      if (range == null) {
        if (_loopRange != null) await _clearLoopInternal();
        return;
      }
      _requireSource();
      final duration = _sourceDurationMs;
      if (duration != null && range.endMs > duration) {
        throw ArgumentError.value(
          range,
          'range',
          'Range exceeds media duration.',
        );
      }
      if (_loopRange?.startMs == range.startMs &&
          _loopRange?.endMs == range.endMs) {
        return;
      }

      final previousPosition = _positionMs;
      final resumePlayback = _playing;
      _configuringLoop = true;
      try {
        await _sentenceLoop.apply(range);
        _loopRange = range;
        _positionMs = range.startMs;
        _playing = false;
        if (resumePlayback) {
          await _player.play();
          _playing = true;
        }
        _error = null;
        _publish();
      } catch (error) {
        await _restoreUnlooped(previousPosition, resumePlayback);
        throw _mapFailure(error);
      } finally {
        _configuringLoop = false;
      }
    });
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _loadGeneration++;
    await Future.wait(
      _subscriptions.map((subscription) => subscription.cancel()),
    );
    try {
      await _player.clearSource();
    } finally {
      final previous = _loadedSource;
      _loadedSource = null;
      await previous?.release?.call();
    }
    await _player.dispose();
    await _events.close();
  }

  Future<void> _clearLoopInternal() async {
    final previousPosition = _positionMs;
    final resumePlayback = _playing;
    _configuringLoop = true;
    try {
      await _player.pause();
      final restoredPosition = _clampPosition(previousPosition);
      await _sentenceLoop.restorePosition(restoredPosition);
      _loopRange = null;
      _positionMs = restoredPosition;
      _playing = false;
      if (resumePlayback) {
        await _player.play();
        _playing = true;
      }
      _publish();
    } catch (error) {
      _processingState = AudioProcessingState.error;
      _error = _mapFailure(error);
      _playing = false;
      _publish();
      rethrow;
    } finally {
      _configuringLoop = false;
    }
  }

  Future<void> _restoreUnlooped(int positionMs, bool resumePlayback) async {
    try {
      await _sentenceLoop.restorePosition(_clampPosition(positionMs));
      _loopRange = null;
      _positionMs = _clampPosition(positionMs);
      _playing = false;
      if (resumePlayback) {
        await _player.play();
        _playing = true;
      }
      _processingState = AudioProcessingState.ready;
      _publish();
    } catch (restoreError) {
      _processingState = AudioProcessingState.error;
      _error = _mapFailure(restoreError);
      _playing = false;
      _publish();
    }
  }

  void _onPosition(Duration value) {
    if (_materialId == null || _loadedSource?.materialId != _materialId) return;
    if (_loading || _configuringLoop || _disposed) return;
    final position = _clampPosition(value.inMilliseconds);
    final loop = _loopRange;
    if (kIsWeb && _playing && loop != null && position >= loop.endMs) {
      _rewindWebLoop(loop);
      return;
    }
    _positionMs = position;
    _publish();
  }

  void _rewindWebLoop(TimeRange loop) {
    if (_webLoopRewindPending) return;
    final generation = _loadGeneration;
    _webLoopRewindPending = true;
    unawaited(
      _enqueue(() async {
            if (generation != _loadGeneration ||
                _loading ||
                !_playing ||
                !identical(loop, _loopRange)) {
              return;
            }
            _configuringLoop = true;
            try {
              final completed =
                  _player.processingState == AudioPortProcessingState.completed;
              if (completed) await _player.pause();
              await _player.seekTo(loop.startMs);
              if (completed) await _player.play();
              _positionMs = loop.startMs;
              _processingState = AudioProcessingState.ready;
              _publish();
            } finally {
              _configuringLoop = false;
            }
          })
          .catchError((Object error) {
            if (!_disposed && generation == _loadGeneration) {
              _onBackendError(error);
            }
          })
          .whenComplete(() {
            _webLoopRewindPending = false;
          }),
    );
  }

  void _onDuration(Duration? value) {
    if (_materialId == null || _loadedSource?.materialId != _materialId) return;
    if (_loading || _configuringLoop || _loopRange != null || _disposed) return;
    _sourceDurationMs = _durationInMs(value);
    _positionMs = _clampPosition(_positionMs);
    _publish();
  }

  void _onBufferedPosition(Duration value) {
    if (_materialId == null || _loadedSource?.materialId != _materialId) return;
    if (_loading || _configuringLoop || _disposed) return;
    _bufferedMs = _clampPosition(value.inMilliseconds);
    _publish();
  }

  void _onPlaying(bool value) {
    if (_materialId == null || _loadedSource?.materialId != _materialId) return;
    if (kDebugMode) {
      PlaybackDiagnostics.eventFor(_materialId, 'backend_playing', {
        'playing': value,
        'positionMs': _positionMs,
      });
    }
    if (_loading || _configuringLoop || _disposed) return;
    _playing = value;
    _publish();
  }

  void _onSpeed(double value) {
    if (_disposed || !value.isFinite) return;
    _speed = value;
    _publish();
  }

  void _onProcessingState(AudioPortProcessingState value) {
    if (_materialId == null || _loadedSource?.materialId != _materialId) return;
    if (kDebugMode) {
      PlaybackDiagnostics.eventFor(_materialId, 'backend_state', {
        'state': value.name,
        'positionMs': _positionMs,
        'bufferedMs': _bufferedMs,
      });
    }
    if (_loading || _configuringLoop || _disposed) return;
    final loop = _loopRange;
    if (kIsWeb &&
        value == AudioPortProcessingState.completed &&
        _playing &&
        loop != null) {
      _rewindWebLoop(loop);
      return;
    }
    _processingState = _mapProcessingState(value);
    if (_processingState == AudioProcessingState.error) {
      _playing = false;
      _error ??= const AudioEngineException(AudioFailure.platform);
      unawaited(_player.pause());
    } else if (_processingState == AudioProcessingState.completed && _playing) {
      _playing = false;
      unawaited(_player.pause());
    }
    _publish();
  }

  void _onBackendError(Object error) {
    if (_materialId == null || _loadedSource?.materialId != _materialId) return;
    if (kDebugMode) {
      PlaybackDiagnostics.eventFor(_materialId, 'backend_error', {
        'type': error.runtimeType.toString(),
      });
    }
    if (_loading || _configuringLoop || _disposed) return;
    _processingState = AudioProcessingState.error;
    _playing = false;
    _error = _mapFailure(error);
    unawaited(_player.pause());
    _publish();
  }

  void _onStreamError(Object error, StackTrace stackTrace) =>
      _onBackendError(error);

  void _onInterruption(AudioPortInterruption interruption) {
    if (_materialId == null) return;
    if (kDebugMode) {
      PlaybackDiagnostics.eventFor(_materialId, 'backend_interruption', {
        'state': interruption.name,
      });
    }
    if (_disposed) return;
    if (interruption == AudioPortInterruption.ended) return;
    if (interruption == AudioPortInterruption.began && !_playing) return;
    unawaited(
      _enqueue(() async {
        await _player.pause();
        _playing = false;
        _error = const AudioEngineException(AudioFailure.interrupted);
        _publish();
      }),
    );
  }

  Future<void> _enqueue(Future<void> Function() operation) {
    final task = _operationTail.catchError((Object _) {}).then((_) async {
      _ensureUsable();
      await operation();
    });
    _operationTail = task.catchError((Object _) {});
    return task;
  }

  void _ensureUsable() {
    if (_disposed) throw StateError('AudioEngine has been disposed.');
  }

  void _requireSource() {
    if (_materialId == null ||
        _loading ||
        _loadedSource?.materialId != _materialId ||
        _processingState == AudioProcessingState.error &&
            _error?.failure != AudioFailure.interrupted) {
      throw const AudioEngineException(AudioFailure.sourceUnavailable);
    }
  }

  int _clampPosition(int value) {
    final lowerBounded = value < 0 ? 0 : value;
    final duration = _sourceDurationMs;
    if (duration == null) return lowerBounded;
    return lowerBounded > duration ? duration : lowerBounded;
  }

  int? _durationInMs(Duration? value) => value?.inMilliseconds;

  AudioProcessingState _mapProcessingState(AudioPortProcessingState state) =>
      switch (state) {
        AudioPortProcessingState.idle =>
          _materialId == null
              ? AudioProcessingState.idle
              : AudioProcessingState.ready,
        AudioPortProcessingState.loading => AudioProcessingState.loading,
        AudioPortProcessingState.buffering => AudioProcessingState.buffering,
        AudioPortProcessingState.ready => AudioProcessingState.ready,
        AudioPortProcessingState.completed => AudioProcessingState.completed,
      };

  AudioEngineException _mapFailure(Object error, {bool loadingSource = false}) {
    if (error is AudioEngineException) return error;
    if (error is FormatException) {
      return const AudioEngineException(AudioFailure.unsupportedFormat);
    }
    if (loadingSource) {
      return const AudioEngineException(AudioFailure.sourceUnavailable);
    }
    return const AudioEngineException(AudioFailure.platform);
  }

  void _throwSuperseded() =>
      throw const AudioEngineException(AudioFailure.superseded);

  void _publish() {
    if (_disposed) return;
    _snapshot = _buildSnapshot();
    _events.add(_snapshot);
  }

  PlaybackSnapshot _buildSnapshot() => PlaybackSnapshot(
    materialId: _materialId,
    positionMs: _positionMs,
    durationMs: _sourceDurationMs,
    bufferedMs: _bufferedMs,
    playing: _playing,
    processingState: _processingState,
    speed: _speed,
    currentLoop: _loopRange,
    error: _error,
  );
}

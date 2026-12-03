import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../audio/audio_engine.dart';
import 'playback_log_store.dart';

/// Bounded local debug journal. No Firebase, network, raw exception text,
/// URLs, filesystem paths, account identifiers or full subtitle bodies.
final class PlaybackJournal {
  PlaybackJournal(this.store, {this.maxEvents = 3000, DateTime Function()? now})
    : now = now ?? DateTime.now;
  final PlaybackLogStore store;
  final int maxEvents;
  final DateTime Function() now;
  final _rows = <Map<String, Object?>>[];
  Future<void>? _loaded;
  Future<void> _tail = Future.value();
  DateTime? _lastScheduled;
  bool _dirty = false;
  bool persistenceFailed = false;

  Future<void> _load() => _loaded ??= _read();
  Future<void> _read() async {
    try {
      final raw = await store.read();
      final prior = <Map<String, Object?>>[];
      for (final line in const LineSplitter().convert(raw)) {
        try {
          final row = jsonDecode(line);
          if (row is Map<String, dynamic>) prior.add(row);
        } catch (_) {
          /* A damaged line must not discard valid rows. */
        }
      }
      _rows.insertAll(0, prior);
    } catch (_) {
      persistenceFailed = true;
    }
    _trim();
  }

  void _trim() {
    final cutoff = now().toUtc().subtract(const Duration(days: 7));
    _rows.removeWhere((r) {
      final time = DateTime.tryParse(r['utc']?.toString() ?? '');
      return time == null || time.isBefore(cutoff);
    });
    if (_rows.length > maxEvents) {
      _rows.removeRange(0, _rows.length - maxEvents);
    }
  }

  void add(Map<String, Object?> row) {
    final timestamp = now();
    _rows.add({
      ...row,
      'utc': timestamp.toUtc().toIso8601String(),
      'localOffsetMinutes': timestamp.timeZoneOffset.inMinutes,
    });
    if (_rows.length > maxEvents) _rows.removeAt(0);
    _dirty = true;
    unawaited(_load());
    final time = now();
    if (_lastScheduled == null ||
        time.difference(_lastScheduled!) >= const Duration(milliseconds: 500)) {
      _lastScheduled = time;
      unawaited(flush());
    }
  }

  Future<void> flush() {
    _tail = _tail.then((_) async {
      await _load();
      if (!_dirty) return;
      _trim();
      _dirty = false;
      try {
        await store.write(_encode());
        persistenceFailed = false;
      } catch (_) {
        persistenceFailed = true;
        _dirty = true;
      }
    });
    return _tail;
  }

  String _encode() {
    const maxBytes = 2 * 1024 * 1024;
    var total = 0;
    final lines = <String>[];
    for (final row in _rows.reversed) {
      final line = jsonEncode(row);
      final size = utf8.encode(line).length + 1;
      if (total + size > maxBytes) break;
      lines.add(line);
      total += size;
    }
    if (lines.length < _rows.length) {
      _rows.removeRange(0, _rows.length - lines.length);
    }
    return lines.reversed.join('\n');
  }

  Future<String> export() async {
    await flush();
    _trim();
    return _encode();
  }
}

final class PlaybackDiagnostics {
  static PlaybackJournal? _journal;
  static final _active = <String, PlaybackTrace>{};
  static final _startupActive = <String, PlaybackTrace>{};
  static final _sources = <String, String>{};
  static int _sequence = 0;
  static PlaybackJournal get _debugJournal =>
      _journal ??= PlaybackJournal(createPlaybackLogStore());

  static PlaybackTrace? begin({
    required String materialId,
    required String title,
    required String word,
    required String category,
    required int occurrence,
    required String surface,
  }) {
    if (!kDebugMode) return null;
    final trace = PlaybackTrace._(
      materialId,
      '${DateTime.now().microsecondsSinceEpoch}-${++_sequence}',
      _debugJournal,
    );
    trace.event('tap', {
      'title': _bounded(title, 300),
      'word': _bounded(word, 120),
      'category': category,
      'occurrence': occurrence,
      'surface': surface,
      'platform': kIsWeb ? 'web' : defaultTargetPlatform.name,
      'schema': 1,
      'source': _sources[materialId] ?? 'unknown',
    });
    return trace;
  }

  /// Distinct from a clip trace. Stage events are bound to this open attempt.
  static PlaybackTrace? beginStartup({
    required String materialId,
    required String title,
    required int generation,
  }) {
    if (!kDebugMode) return null;
    final previous = _startupActive[materialId];
    previous?.event('startup_cancelled', {'reason': 'superseded'});
    previous?.close();
    final trace = PlaybackTrace._(
      materialId,
      '${DateTime.now().microsecondsSinceEpoch}-${++_sequence}',
      _debugJournal,
    );
    _startupActive[materialId] = trace;
    trace.event('startup_begin', {
      'title': _bounded(title, 300),
      'generation': generation,
      'schema': 2,
      'platform': kIsWeb ? 'web' : defaultTargetPlatform.name,
    });
    return trace;
  }

  /// A separate, anonymous speculative attempt. No material ID or URL in rows.
  static PlaybackTrace? beginPrewarm() {
    if (!kDebugMode) return null;
    return PlaybackTrace._(
      '',
      '${DateTime.now().microsecondsSinceEpoch}-${++_sequence}',
      _debugJournal,
    );
  }

  /// A response may finish after cancellation closes the attempt's trace.
  /// Keep its original anonymous attempt identity instead of attributing it
  /// to whichever candidate runs next.
  static void prewarmOriginReceived(String attemptId, int bytes) {
    if (!kDebugMode) return;
    _debugJournal.add({
      'trace': attemptId,
      'event': 'prewarm_origin_received',
      'bytes': bytes,
    });
  }

  /// Anonymous, bounded prefetch observation; no cache key or media identity.
  static void prefetchObservation(
    String observation,
    String outcome,
    int bytes,
  ) {
    if (!kDebugMode) return;
    _debugJournal.add({
      'trace': 'prefetch-$observation',
      'event': 'prefetch_observation',
      'outcome': outcome,
      'bytes': bytes,
    });
  }

  /// Capture at entry; do not look up a later generation after awaiting.
  static PlaybackTrace? startupFor(String materialId) =>
      kDebugMode ? _startupActive[materialId] : null;

  static String _bounded(String value, int max) {
    final clean = value.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ');
    return clean.length <= max ? clean : clean.substring(0, max);
  }

  static void source(String materialId, String kind) {
    if (!kDebugMode) return;
    _sources.remove(materialId);
    _sources[materialId] = kind;
    if (_sources.length > 64) _sources.remove(_sources.keys.first);
    eventFor(materialId, 'source', {'kind': kind});
  }

  static void eventFor(
    String? materialId,
    String event,
    Map<String, Object?> data,
  ) {
    if (!kDebugMode || materialId == null) return;
    _active[materialId]?.event(event, data);
    // Lower-level events correlate by material; stage events use a specific trace.
    _startupActive[materialId]?.event(event, data);
  }

  @visibleForTesting
  static void installTestJournal(PlaybackJournal? journal) {
    if (!kDebugMode) return;
    _active.clear();
    _startupActive.clear();
    _sources.clear();
    _journal = journal;
  }

  static Future<String> export() async =>
      kDebugMode ? _debugJournal.export() : '';
}

final class PlaybackTrace {
  PlaybackTrace._(this.materialId, this.id, this.journal);
  final String materialId, id;
  final PlaybackJournal journal;
  final _clock = Stopwatch()..start();
  bool _closed = false;
  String? _lastState;
  int _lastSample = -1000;
  int? _firstPosition;
  bool _advanced = false;

  void attach() {
    if (!kDebugMode || _closed) return;
    PlaybackDiagnostics._active[materialId] = this;
  }

  void event(String name, [Map<String, Object?> data = const {}]) {
    if (!kDebugMode || _closed) return;
    journal.add({
      'trace': id,
      'elapsedMs': _clock.elapsedMilliseconds,
      'event': name,
      ...data,
    });
    if (name.startsWith('startup_')) {
      // Console excludes the title and all raw error/request content.
      debugPrint(
        'ELP_STARTUP trace=$id event=$name stage=${data['stage'] ?? '-'} '
        'elapsedMs=${_clock.elapsedMilliseconds} outcome=${data['outcome'] ?? '-'}',
      );
    }
  }

  Future<T> stage<T>(String name, Future<T> Function() action) async {
    final clock = Stopwatch()..start();
    event('startup_stage_begin', {'stage': name});
    try {
      final result = await action();
      event('startup_stage_end', {
        'stage': name,
        'durationMs': clock.elapsedMilliseconds,
        'outcome': 'ok',
      });
      return result;
    } catch (error) {
      event('startup_stage_end', {
        'stage': name,
        'durationMs': clock.elapsedMilliseconds,
        'outcome': 'error',
        'type': error.runtimeType.toString(),
      });
      rethrow;
    }
  }

  void snapshot(String name, PlaybackSnapshot s, {bool sample = false}) {
    if (!kDebugMode || _closed) return;
    final state =
        '${s.processingState.name}/${s.playing}/${s.error?.failure.name}';
    if (sample) {
      if (s.playing && s.processingState == AudioProcessingState.ready) {
        _firstPosition ??= s.positionMs;
        if (!_advanced && s.positionMs > _firstPosition!) {
          _advanced = true;
          event('first_position_advance', {'positionMs': s.positionMs});
        }
      }
      final elapsed = _clock.elapsedMilliseconds;
      if (state == _lastState && elapsed - _lastSample < 1000) return;
      _lastState = state;
      _lastSample = elapsed;
    }
    event(name, {
      'positionMs': s.positionMs,
      'bufferedMs': s.bufferedMs,
      'durationMs': s.durationMs,
      'playing': s.playing,
      'state': s.processingState.name,
      'speed': s.speed,
      'failure': s.error?.failure.name,
      'loopStartMs': s.currentLoop?.startMs,
      'loopEndMs': s.currentLoop?.endMs,
    });
  }

  void close() {
    if (!kDebugMode || _closed) return;
    event('trace_end');
    _closed = true;
    if (identical(PlaybackDiagnostics._active[materialId], this)) {
      PlaybackDiagnostics._active.remove(materialId);
    }
    if (identical(PlaybackDiagnostics._startupActive[materialId], this)) {
      PlaybackDiagnostics._startupActive.remove(materialId);
    }
    unawaited(journal.flush());
  }
}

/// Release calls only the original operation; no journal or clock is created.
Future<T> traceStartupStage<T>(
  PlaybackTrace? trace,
  String name,
  Future<T> Function() action,
) => kDebugMode && trace != null ? trace.stage(name, action) : action();

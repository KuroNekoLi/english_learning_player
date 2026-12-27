import 'dart:async';

import '../../../core/media_cache/media_cache_playback_gateway.dart';
import '../../library/domain/material_repository.dart';

typedef PrewarmCandidate = Future<int> Function(
  LearningMaterial material,
  PrewarmCancellation cancellation,
  bool Function(int bytes) reserve,
);

/// A single low-priority lane. Budgets count attempted bytes before origin
/// fetch (including failed/cancelled fetches), not just successful downloads.
final class PlaybackPrewarmCoordinator {
  PlaybackPrewarmCoordinator({
    required this.prepare,
    required this.isAllowed,
    this.debounce = const Duration(milliseconds: 500),
    DateTime Function()? now,
    this.onEvent,
  }) : _now = now ?? DateTime.now;

  final PrewarmCandidate prepare;
  final bool Function() isAllowed;
  final Duration debounce;
  final DateTime Function() _now;
  final void Function(String, Map<String, Object?>)? onEvent;
  static const chunkBudget = 256 * 1024;
  static const roundBudget = 2 * chunkBudget;
  static const windowBudget = 4 * 1024 * 1024;
  static const maxAttempts = 8;
  static const window = Duration(minutes: 10);

  final _charges = <({DateTime at, int bytes})>[];
  final _attempts = <DateTime>[];
  final _recent = <String, DateTime>{};
  Object? _owner;
  Timer? _timer;
  PrewarmCancellation? _token;
  List<LearningMaterial> _pending = const [];
  String? _signature;
  bool _running = false;
  bool _disposed = false;
  bool _debounced = false;

  static bool eligible(LearningMaterial m) =>
      m.status == MaterialStatus.cloudReady &&
      (!m.hasOfflineAudio || m.cloudAudioUpdateAvailable) &&
      m.byteLength > 0;

  String _key(LearningMaterial m) => '${m.id}:${m.audioSha256 ?? ""}';

  void schedule(Object owner, Iterable<LearningMaterial> materials) {
    if (_disposed) return;
    if (!isAllowed()) {
      cancel(owner: owner);
      return;
    }
    final seen = <String>{};
    final candidates = materials
        .where((m) => eligible(m) && seen.add(_key(m)))
        .take(2)
        .toList(growable: false);
    final signature = candidates.map(_key).join('|');
    if (identical(_owner, owner) && _signature == signature) return;
    cancel();
    _owner = owner;
    _signature = signature;
    _pending = candidates;
    _timer = Timer(debounce, () {
      _debounced = true;
      unawaited(_pump());
    });
  }

  void cancel({Object? owner}) {
    if (owner != null && !identical(owner, _owner)) return;
    _timer?.cancel();
    _timer = null;
    _pending = const [];
    _signature = null;
    _owner = null;
    _debounced = false;
    _token?.cancel();
  }

  void _prune(DateTime now) {
    final cutoff = now.subtract(window);
    _charges.removeWhere((c) => !c.at.isAfter(cutoff));
    _attempts.removeWhere((t) => !t.isAfter(cutoff));
    _recent.removeWhere((_, at) => !at.isAfter(cutoff));
  }

  Future<void> _pump() async {
    if (_disposed || _running || !_debounced || !isAllowed()) return;
    _debounced = false;
    _running = true;
    final token = _token = PrewarmCancellation();
    final candidates = _pending;
    var round = 0;
    try {
      for (final material in candidates) {
        if (token.cancelled || _disposed || !isAllowed()) break;
        final now = _now();
        _prune(now);
        final key = _key(material);
        if (_recent.containsKey(key)) continue;
        if (_attempts.length >= maxAttempts) break;
        _recent[key] = now;
        _attempts.add(now);
        var candidateBytes = 0;
        final clock = Stopwatch()..start();
        onEvent?.call('prewarm_begin', {
          'candidate': candidates.indexOf(material),
        });
        try {
          await prepare(material, token, (bytes) {
            _prune(_now());
            if (token.cancelled ||
                _disposed ||
                !isAllowed() ||
                bytes <= 0 ||
                candidateBytes + bytes > chunkBudget ||
                round + bytes > roundBudget ||
                _charges.fold<int>(0, (n, c) => n + c.bytes) + bytes >
                    windowBudget) {
              return false;
            }
            candidateBytes += bytes;
            round += bytes;
            _charges.add((at: _now(), bytes: bytes));
            return true;
          });
          onEvent?.call('prewarm_end', {
            'outcome': token.cancelled
                ? 'cancelled'
                : candidateBytes > 0
                ? 'origin_attempt_completed'
                : 'no_origin_charged',
            'chargedBytes': candidateBytes,
            'durationMs': clock.elapsedMilliseconds,
          });
        } catch (_) {
          onEvent?.call('prewarm_end', {
            'outcome': token.cancelled ? 'cancelled' : 'failed',
            'chargedBytes': candidateBytes,
            'durationMs': clock.elapsedMilliseconds,
          });
        }
      }
    } finally {
      token.cancel();
      _running = false;
      if (identical(_token, token)) _token = null;
      if (_debounced && !_disposed) unawaited(_pump());
    }
  }

  void dispose() {
    _disposed = true;
    cancel();
  }
}

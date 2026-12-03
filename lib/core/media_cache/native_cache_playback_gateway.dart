import 'dart:io';
import 'dart:async';

import 'package:flutter/foundation.dart' show kDebugMode;

import '../diagnostics/playback_diagnostics.dart';

import '../audio/audio_engine.dart';
import 'cache_factory_native.dart';
import 'media_cache_playback_gateway.dart';
import 'native_cached_playback.dart';
import 'loopback_media_gateway.dart';
import 'adaptive_prefetch_budget.dart';
import 'remote_playback_descriptor.dart';
import 'range_fetcher.dart';
import 'cache_key.dart';

final class NativeCachePlaybackGateway
    implements MediaCachePlaybackGateway, PlaybackPrewarmGateway {
  NativeCachePlaybackGateway(this._create);
  final Future<NativeMediaCache> Function() _create;
  Future<NativeMediaCache>? _cache;
  final _active = <NativeCachedPlayback, LoopbackMediaGateway>{};
  final _direct = <Object, String>{};
  final _unsupported = <String>{};
  final _budgets = <({String profile, String key}), AdaptivePrefetchBudget>{};
  final _opening = <({String profile, String key}), int>{};
  final _epochs = <String, int>{};
  final _cleaning = <String, Future<void>>{};
  final _prewarming = <String, PrewarmCancellation>{};
  final _prefetched = <CacheKey, ({DateTime at, int bytes})>{};

  Future<NativeMediaCache> _instance() => _cache ??= _create();

  @override
  Future<void> initializeCache() async {
    final attempt = _instance();
    NativeMediaCache cache;
    try {
      cache = await attempt;
    } catch (_) {
      if (identical(_cache, attempt)) _cache = null;
      rethrow;
    }
    // Recover failure is retried by this same manager, not a new concurrent one.
    await cache.manager.initialize();
  }

  @override
  Future<int> prefetchFirstChunk(
    RemotePlaybackDescriptor descriptor, {
    required Future<bool> Function(RemotePlaybackDescriptor) isCurrent,
    required PrewarmCancellation cancellation,
    required bool Function(int bytes) reserve,
  }) async {
    final profile = descriptor.profileId;
    if (_prewarming.containsKey(profile)) return 0;
    _prewarming[profile] = cancellation;
    final epoch = generation(profile);
    bool current() =>
        !cancellation.cancelled &&
        generation(profile) == epoch &&
        !_cleaning.containsKey(profile);
    Future<bool> guard(RemotePlaybackDescriptor d) async =>
        current() && await isCurrent(d) && current();
    try {
      if (!await guard(descriptor) ||
          hasActiveSource(profile) ||
          _unsupported.contains(descriptor.key.value)) {
        return 0;
      }
      final cache = await _instance();
      if (!await guard(descriptor)) return 0;
      // Do not reactivate revoked profiles speculatively. Normal playback
      // may reactivate only after a fresh authorized open.
      final lease = await cache.manager.open(descriptor, guard);
      if (lease == null) return 0;
      final token = RangeCancellation();
      unawaited(cancellation.whenCancelled.then((_) => token.cancel()));
      if (!current()) token.cancel();
      var charged = 0;
      var received = 0;
      try {
        final end = descriptor.byteLength.clamp(0, cache.manager.chunkBytes);
        await for (final bytes in cache.reader.readRange(
          lease,
          0,
          end,
          cancellation: token,
          speculative: true,
          beforeFetch: (bytes, token) async {
            token.check();
            if (!await guard(descriptor) ||
                hasActiveSource(profile) ||
                !reserve(bytes)) {
              throw const RangeFetchException(RangeFailure.cancelled);
            }
            charged += bytes;
          },
        )) {
          if (!await guard(descriptor)) {
            token.cancel();
          } else {
            received += bytes.length;
          }
        }
        if (kDebugMode &&
            charged > 0 &&
            received == end &&
            await guard(descriptor)) {
          final verified = await cache.manager.readChunk(lease, 0);
          if (verified != null && await guard(descriptor)) {
            _prefetched[descriptor.key] = (
              at: DateTime.now(),
              bytes: verified.length,
            );
            _prunePrefetched();
          }
        }
        return charged;
      } finally {
        token.cancel();
        await cache.manager.release(lease);
      }
    } finally {
      if (identical(_prewarming[profile], cancellation)) {
        _prewarming.remove(profile);
      }
    }
  }

  void _prunePrefetched() {
    if (!kDebugMode) return;
    final cutoff = DateTime.now().subtract(const Duration(minutes: 10));
    _prefetched.removeWhere((_, item) => item.at.isBefore(cutoff));
    while (_prefetched.length > 32) {
      _prefetched.remove(_prefetched.keys.first);
    }
  }

  @override
  int generation(String profileId) => _epochs[profileId] ?? 0;

  @override
  bool hasActiveSource(String profileId) =>
      _direct.containsValue(profileId) ||
      _active.keys.any((source) => source.descriptor.profileId == profileId);

  @override
  Future<MediaSource> open(
    RemotePlaybackDescriptor descriptor, {
    required Future<bool> Function(RemotePlaybackDescriptor) isCurrent,
    required Future<RemotePlaybackDescriptor?> Function(
      RemotePlaybackDescriptor,
    )
    refresh,
  }) async {
    final trace = PlaybackDiagnostics.startupFor(descriptor.materialId);
    final profile = descriptor.profileId;
    _prewarming[profile]?.cancel();
    final epoch = _epochs[profile] ?? 0;
    Future<bool> guard(RemotePlaybackDescriptor d) async =>
        (_epochs[profile] ?? 0) == epoch &&
        !_cleaning.containsKey(profile) &&
        await isCurrent(d) &&
        (_epochs[profile] ?? 0) == epoch &&
        !_cleaning.containsKey(profile);

    Future<MediaSource> direct() async {
      if (!await guard(descriptor)) {
        throw StateError('Playback authorization changed');
      }
      final token = Object();
      _direct[token] = profile;
      return MediaSource(
        materialId: descriptor.materialId,
        uri: descriptor.uri,
        release: () {
          _direct.remove(token);
        },
      );
    }

    if (!await guard(descriptor)) {
      throw StateError('Playback authorization changed');
    }
    final key = descriptor.key.value;
    if (_unsupported.contains(key)) return direct();
    NativeMediaCache cache;
    try {
      cache = await traceStartupStage(trace, 'cache_instance', _instance);
    } on Exception {
      // Cache-directory creation is optional; authorization is not.
      _cache = null;
      return direct();
    }
    if (!await guard(descriptor)) {
      throw StateError('Playback authorization changed');
    }
    try {
      await cache.manager.reactivateScope(profile);
      final lease = await traceStartupStage(
        trace,
        'cache_lease',
        () => cache.manager.open(descriptor, guard),
      );
      if (lease == null) {
        throw StateError('Cache lease unavailable or revoked');
      }
      if (!await guard(descriptor)) {
        await cache.manager.release(lease);
        throw StateError('Playback authorization changed');
      }
      final source = NativeCachedPlayback(
        cache,
        lease,
        isCurrent: guard,
        refresh: refresh,
        onUnsupported: () => _unsupported.add(key),
        onCacheHit: kDebugMode
            ? (index) {
                if (index != 0) return;
                _prunePrefetched();
                final prepared = _prefetched.remove(descriptor.key);
                if (prepared != null) {
                  trace?.event('startup_prefetch_hit', {
                    'chunkBytes': prepared.bytes,
                  });
                }
              }
            : null,
      );
      LoopbackMediaGateway? loopback;
      final identity = (profile: profile, key: key);
      final alreadyOpening = (_opening[identity] ?? 0) > 0;
      _opening[identity] = (_opening[identity] ?? 0) + 1;
      try {
        // Reuse only an inactive version budget; concurrent sources must
        // not mutate each other's play/pause state.
        final activeSame =
            alreadyOpening ||
            _active.keys.any((s) => s.descriptor.key == descriptor.key);
        final budget = activeSame
            ? AdaptivePrefetchBudget()
            : (_budgets.remove(identity) ?? AdaptivePrefetchBudget());
        if (!activeSame) {
          _budgets[identity] = budget;
          if (_budgets.length > 32) _budgets.remove(_budgets.keys.first);
        }
        loopback = await traceStartupStage<LoopbackMediaGateway>(
          trace,
          'loopback_start',
          () => LoopbackMediaGateway.start(
            source,
            budget: budget,
            chunkBytes: cache.manager.chunkBytes,
            diagnostic: kDebugMode
                ? (event) {
                    PlaybackDiagnostics.eventFor(
                      descriptor.materialId,
                      'gateway',
                      {
                        'rangeEvent': event['event'],
                        for (final key in [
                          'generation',
                          'id',
                          'requestGeneration',
                          'start',
                          'end',
                          'active',
                          'method',
                          'status',
                          'sent',
                          'cancelled',
                          'failure',
                          'type',
                          'oldRequests',
                        ])
                          if (event.containsKey(key)) key: event[key],
                        'originRequests': cache.reader.originRequests,
                        'originBytes': cache.reader.originBytes,
                        'cacheHitBytes': cache.reader.hitBytes,
                      },
                    );
                  }
                : null,
          ),
        );
        if (!await guard(descriptor)) {
          throw StateError('Playback authorization changed');
        }
      } catch (_) {
        await loopback?.close();
        await source.close();
        rethrow;
      } finally {
        final remaining = (_opening[identity] ?? 1) - 1;
        if (remaining == 0) {
          _opening.remove(identity);
        } else {
          _opening[identity] = remaining;
        }
      }
      final server = loopback;
      _active[source] = server;
      return MediaSource(
        materialId: descriptor.materialId,
        uri: descriptor.uri,
        rangeSource: server,
        release: () async {
          try {
            await server.close();
            await source.close();
          } finally {
            _active.remove(source);
          }
        },
      );
    } on FileSystemException {
      return direct();
    }
  }

  @override
  Future<void> revokeProfile(String profileId) {
    _prewarming[profileId]?.cancel();
    if (kDebugMode) {
      _prefetched.removeWhere(
        (key, _) => key.scope == CacheKey.scopeFor(profileId),
      );
    }
    _epochs[profileId] = (_epochs[profileId] ?? 0) + 1;
    _direct.removeWhere((_, profile) => profile == profileId);
    _budgets.removeWhere((identity, _) => identity.profile == profileId);
    final running = _cleaning[profileId];
    if (running != null) return running;
    final operation = _revoke(profileId).whenComplete(() {
      _cleaning.remove(profileId);
    });
    _cleaning[profileId] = operation;
    return operation;
  }

  Future<void> _revoke(String profileId) async {
    final cache = await _instance();
    // Cancel work even if the playback owner failed to detach normally.
    cache.reader.cancelScope(profileId);
    try {
      await cache.revokeProfile(profileId);
    } finally {
      final sources = _active.keys
          .where((s) => s.descriptor.profileId == profileId)
          .toList();
      for (final source in sources) {
        try {
          await _active[source]?.close();
          await source.close();
        } finally {
          _active.remove(source);
        }
      }
    }
  }
}

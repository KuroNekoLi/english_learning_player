import '../audio/audio_engine.dart';
import '../sync/sync_contracts.dart';
import 'cache_factory_native.dart';
import 'cache_lease.dart';
import 'remote_playback_descriptor.dart';
import 'range_fetcher.dart';
import 'adaptive_prefetch_budget.dart';

/// A source owns leases until the engine detaches it. Refresh never changes
/// media identity. The caller checks current consent and account on each read.
final class NativeCachedPlayback implements MediaByteSource {
  NativeCachedPlayback(
    this.cache,
    CacheLease lease, {
    required this.isCurrent,
    required this.refresh,
    required this.onUnsupported,
    this.onCacheHit,
    this.onOriginChunk,
    DateTime Function()? now,
  }) : _lease = lease,
       _now = now ?? DateTime.now {
    _leases.add(lease);
  }

  final NativeMediaCache cache;
  final Future<bool> Function(RemotePlaybackDescriptor) isCurrent;
  final Future<RemotePlaybackDescriptor?> Function(RemotePlaybackDescriptor)
  refresh;
  final void Function() onUnsupported;
  final void Function(int index)? onCacheHit;
  final void Function(int index)? onOriginChunk;
  final DateTime Function() _now;
  CacheLease _lease;
  final _leases = <CacheLease>{};
  Future<CacheLease>? _refreshing;
  bool _closed = false;
  bool _denied = false;
  bool _unsupported = false;
  AdaptivePrefetchBudget? originBudget;

  RemotePlaybackDescriptor get descriptor => _lease.descriptor;
  @override
  int get byteLength => descriptor.byteLength;
  @override
  String get contentType => descriptor.mediaType;

  Future<void> _guard() async {
    if (_closed || _denied) {
      throw const RangeFetchException(RangeFailure.unauthorized);
    }
    if (!await isCurrent(descriptor)) {
      if (_closed || _denied) {
        throw const RangeFetchException(RangeFailure.unauthorized);
      }
      _denied = true;
      for (final lease in _leases) {
        cache.reader.cancelLease(lease);
      }
      // A confirmed local consent/version loss must not keep readable bytes.
      if (!_closed) await cache.manager.invalidate(descriptor.key);
      throw const RangeFetchException(RangeFailure.unauthorized);
    }
    if (_closed || _denied) {
      throw const RangeFetchException(RangeFailure.unauthorized);
    }
  }

  @override
  Future<void> validate() async {
    await _guard();
    if (!descriptor.expiresAt.isAfter(_now())) await _renew(_lease);
  }

  Future<void> _denyVersion() async {
    if (_denied) return;
    _denied = true;
    for (final lease in _leases) {
      cache.reader.cancelLease(lease);
    }
    if (!_closed) await cache.manager.invalidate(descriptor.key);
  }

  Future<CacheLease> _renew(CacheLease observed) async {
    await _guard();
    if (!identical(observed, _lease)) return _lease;
    return _refreshing ??= _performRefresh().whenComplete(
      () => _refreshing = null,
    );
  }

  Future<CacheLease> _performRefresh() async {
    final previous = descriptor;
    RemotePlaybackDescriptor? next;
    try {
      next = await refresh(previous);
    } on SyncFailure catch (error) {
      if (error.kind != SyncFailureKind.transient) {
        _denied = true;
        await cache.manager.invalidate(previous.key);
      }
      rethrow;
    }
    if (next == null ||
        next.key != previous.key ||
        next.byteLength != previous.byteLength ||
        next.mediaType != previous.mediaType ||
        next.storagePath != previous.storagePath) {
      _denied = true;
      await cache.manager.invalidate(previous.key);
      throw const RangeFetchException(RangeFailure.unauthorized);
    }
    await _guard();
    final lease = await cache.manager.open(next, isCurrent);
    if (lease == null) {
      throw const RangeFetchException(RangeFailure.unauthorized);
    }
    if (_closed || _denied) {
      await cache.manager.release(lease);
      throw const RangeFetchException(RangeFailure.unauthorized);
    }
    _leases.add(lease);
    _lease = lease;
    return lease;
  }

  @override
  Stream<List<int>> read(int start, int endExclusive) =>
      readCancellable(start, endExclusive);

  Stream<List<int>> readCancellable(
    int start,
    int endExclusive, {
    RangeCancellation? cancellation,
  }) async* {
    if (start < 0 || endExclusive > byteLength || start >= endExclusive) {
      throw RangeError('Invalid playback range');
    }
    var offset = start;
    while (offset < endExclusive) {
      cancellation?.check();
      await _guard();
      cancellation?.check();
      final chunk = cache.manager.chunkBytes;
      final index = offset ~/ chunk;
      final end = ((index + 1) * chunk).clamp(offset, endExclusive);
      var lease = _lease;
      if (!lease.descriptor.expiresAt.isAfter(
        _now().add(const Duration(seconds: 10)),
      )) {
        lease = await _renew(lease);
      }
      var retried = false;
      while (offset < end) {
        try {
          int? cacheHit;
          await for (final bytes in cache.reader.readRange(
            lease,
            offset,
            end,
            cancellation: cancellation,
            onCacheHit: onCacheHit == null ? null : (index) => cacheHit = index,
            onOriginReceived: onOriginChunk == null
                ? null
                : (_) => onOriginChunk!(index),
            beforeFetch: originBudget == null
                ? null
                : (bytes, cancellation) => originBudget!.acquire(
                    bytes,
                    cancellation.whenCancelled,
                    () => cancellation.cancelled,
                  ),
          )) {
            await _guard();
            cancellation?.check();
            if (cacheHit case final index?) {
              onCacheHit?.call(index);
              cacheHit = null;
            }
            offset += bytes.length;
            yield bytes;
          }
          if (offset != end) {
            throw const RangeFetchException(RangeFailure.cancelled);
          }
        } on RangeFetchException catch (e) {
          if (e.failure == RangeFailure.unsupported) {
            _unsupported = true;
            onUnsupported();
          }
          if (e.failure != RangeFailure.unauthorized) rethrow;
          if (retried) {
            await _denyVersion();
            rethrow;
          }
          retried = true;
          lease = await _renew(lease);
        } on StateError {
          // Expiry can occur while a chunk is in flight. Other lease errors
          // (revocation, version conflict) must not trigger fallback.
          if (retried || lease.descriptor.expiresAt.isAfter(_now())) rethrow;
          retried = true;
          lease = await _renew(lease);
        }
      }
    }
  }

  @override
  Future<Uri?> fallbackUri() async {
    if (!_unsupported || _closed || _denied) return null;
    // Only a confirmed Range-unsupported response can bypass the cache.
    final next = await _renew(_lease);
    await _guard();
    return next.descriptor.uri;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final leases = _leases.toList();
    _leases.clear();
    for (final lease in leases) {
      cache.reader.cancelLease(lease);
    }
    await Future.wait(leases.map(cache.manager.release));
  }
}

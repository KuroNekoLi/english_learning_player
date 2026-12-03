import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'cache_index.dart';
import 'cache_key.dart';
import 'cache_lease.dart';
import 'media_cache_manager.dart';
import 'range_fetcher.dart';

typedef OriginBudgetGate = Future<void> Function(
  int bytes,
  RangeCancellation cancellation,
);

/// Native range reader. Foreground and speculative flights are isolated so
/// cancelling or denying prefetch cannot fail a foreground consumer.
final class NativeRangeReader {
  NativeRangeReader(
    this.manager,
    this.fetcher, {
    this.maxGlobal = 4,
    this.maxPerMedia = 2,
  }) {
    if (maxGlobal <= 0 || maxPerMedia <= 0) {
      throw ArgumentError('Invalid concurrency');
    }
  }

  final MediaCacheManager manager;
  final RangeFetcher fetcher;
  final int maxGlobal, maxPerMedia;
  final _flights = <(ChunkId, bool), _Flight>{};
  final _queue = <_Flight>[];
  final _running = <_Flight>{};
  final _readers = <RangeCancellation, CacheLease>{};
  bool _closed = false;

  int originRequests = 0;
  int originBytes = 0;
  int hitBytes = 0;

  Stream<Uint8List> readRange(
    CacheLease lease,
    int start,
    int endExclusive, {
    OriginBudgetGate? beforeFetch,
    RangeCancellation? cancellation,
    bool speculative = false,
    void Function(int index)? onCacheHit,
    void Function(int bytes)? onOriginReceived,
  }) {
    if (_closed) throw StateError('Range reader closed');
    if (start < 0 ||
        endExclusive <= start ||
        endExclusive > lease.descriptor.byteLength) {
      throw RangeError('Invalid media byte range');
    }
    final token = RangeCancellation();
    Completer<void>? paused;
    late StreamController<Uint8List> controller;
    Future<void> run() async {
      _readers[token] = lease;
      if (cancellation != null) {
        if (cancellation.cancelled) token.cancel();
        unawaited(cancellation.whenCancelled.then((_) => token.cancel()));
      }
      try {
        if (_closed) throw StateError('Range reader closed');
        final chunkBytes = manager.chunkBytes;
        var offset = start;
        while (offset < endExclusive) {
          if (paused case final gate?) {
            await Future.any([gate.future, token.whenCancelled]);
          }
          token.check();
          await manager.validateLease(lease);
          final index = offset ~/ chunkBytes;
          final bytes = await _chunk(
            lease,
            index,
            token,
            beforeFetch,
            speculative,
            onCacheHit,
            onOriginReceived,
          );
          token.check();
          await manager.validateLease(lease);
          token.check();
          final within = offset % chunkBytes;
          final count = (endExclusive - offset).clamp(0, bytes.length - within);
          if (count <= 0) {
            throw const RangeFetchException(RangeFailure.invalidResponse);
          }
          controller.add(Uint8List.sublistView(bytes, within, within + count));
          offset += count;
        }
      } catch (error, stack) {
        if (!token.cancelled) controller.addError(error, stack);
      } finally {
        token.cancel();
        _readers.remove(token);
        unawaited(controller.close());
      }
    }

    controller = StreamController<Uint8List>(
      onListen: () => unawaited(run()),
      onPause: () => paused ??= Completer<void>(),
      onResume: () {
        paused?.complete();
        paused = null;
      },
      onCancel: token.cancel,
    );
    return controller.stream;
  }

  Future<Uint8List> _chunk(
    CacheLease lease,
    int index,
    RangeCancellation token,
    OriginBudgetGate? beforeFetch,
    bool speculative,
    void Function(int index)? onCacheHit,
    void Function(int bytes)? onOriginReceived,
  ) async {
    Uint8List? cached;
    try {
      cached = await manager.readChunk(lease, index);
    } on FileSystemException {
      // Disk failure is a cache miss, not a permission bypass.
      await manager.validateLease(lease);
    }
    token.check();
    if (cached != null) {
      hitBytes += cached.length;
      onCacheHit?.call(index);
      return cached;
    }
    final id = (
      key: lease.descriptor.key,
      chunkBytes: manager.chunkBytes,
      index: index,
    );
    final flightKey = (id, speculative);
    var flight = _flights[flightKey];
    if (flight == null || flight.cancel.cancelled) {
      flight = _Flight(id, speculative);
      _flights[flightKey] = flight;
      _queue.add(flight);
    }
    final current = flight;
    current.consumers[token] = lease;
    if (beforeFetch != null) current.gates[token] = beforeFetch;
    // Attach the observation to the flight, not a mutable global counter.
    current.onOriginReceived ??= onOriginReceived;
    // Attach error handling before allowing a queued flight to start.
    final result = Future.any<Uint8List>([
      current.result.future,
      token.whenCancelled.then<Uint8List>(
        (_) => throw const RangeFetchException(RangeFailure.cancelled),
      ),
    ]);
    _pump();
    try {
      return await result;
    } finally {
      current.consumers.remove(token);
      current.gates.remove(token);
      if (current.consumers.isEmpty && !current.result.isCompleted) {
        current.cancel.cancel();
        if (_queue.remove(current)) {
          current.result.completeError(
            const RangeFetchException(RangeFailure.cancelled),
          );
          if (identical(_flights[flightKey], current)) {
            _flights.remove(flightKey);
          }
        }
      }
      _pump();
    }
  }

  void _pump() {
    while (_running.length < maxGlobal) {
      bool runnable(_Flight f) =>
          !f.cancel.cancelled &&
          _running.where((r) => r.id.key == f.id.key).length < maxPerMedia;
      var index = _queue.indexWhere((f) => !f.speculative && runnable(f));
      if (index < 0) index = _queue.indexWhere(runnable);
      if (index < 0) break;
      final flight = _queue.removeAt(index);
      _running.add(flight);
      unawaited(_run(flight));
    }
  }

  CacheLease _consumer(_Flight f) {
    for (final item in f.consumers.entries) {
      if (!item.key.cancelled) return item.value;
    }
    throw const RangeFetchException(RangeFailure.cancelled);
  }

  Future<void> _run(_Flight f) async {
    try {
      f.cancel.check();
      var lease = _consumer(f);
      await manager.validateLease(lease);
      // The preceding flight might have committed before this was scheduled.
      Uint8List? cached;
      try {
        cached = await manager.readChunk(lease, f.id.index);
      } on FileSystemException {
        await manager.validateLease(lease);
      }
      f.cancel.check();
      if (cached != null) {
        hitBytes += cached.length;
        f.result.complete(cached);
        return;
      }
      lease = _consumer(f);
      await manager.validateLease(lease);
      final start = f.id.index * f.id.chunkBytes;
      final end = (start + f.id.chunkBytes).clamp(
        start,
        lease.descriptor.byteLength,
      );
      // Charge actual origin work once, after single-flight and disk lookup.
      for (final item in f.gates.entries.toList()) {
        if (item.key.cancelled) continue;
        await item.value(end - start, f.cancel);
        break;
      }
      f.cancel.check();
      lease = _consumer(f);
      await manager.validateLease(lease);
      originRequests++;
      final bytes = await fetcher.fetch(lease.descriptor, start, end, f.cancel);
      originBytes += bytes.length;
      f.onOriginReceived?.call(bytes.length);
      f.cancel.check();
      lease = _consumer(f);
      await manager.validateLease(lease);
      try {
        await manager.writeChunk(lease, f.id.index, bytes);
      } on FileSystemException {
        // A full or purged disk must not interrupt authorized playback.
      }
      f.cancel.check();
      await manager.validateLease(lease);
      f.result.complete(bytes);
    } catch (error, stack) {
      f.result.completeError(error, stack);
    } finally {
      _running.remove(f);
      final key = (f.id, f.speculative);
      if (identical(_flights[key], f)) _flights.remove(key);
      _pump();
    }
  }

  /// Cancel before releasing an audio source or revoking the account.
  void cancelLease(CacheLease lease) {
    for (final entry in _readers.entries.toList()) {
      if (identical(entry.value, lease)) entry.key.cancel();
    }
  }

  void cancelScope(String profileId) {
    if (fetcher case final NativeRangeFetcher native) {
      native.revokeProfile(profileId);
    }
    final scope = CacheKey.scopeFor(profileId);
    for (final entry in _readers.entries.toList()) {
      if (entry.value.descriptor.key.scope == scope) entry.key.cancel();
    }
  }

  void close() {
    _closed = true;
    if (fetcher case final NativeRangeFetcher native) {
      native.close();
    }
    for (final token in _readers.keys.toList()) {
      token.cancel();
    }
  }
}

final class _Flight {
  _Flight(this.id, this.speculative);
  final bool speculative;
  final ChunkId id;
  final cancel = RangeCancellation();
  final result = Completer<Uint8List>();
  final consumers = <RangeCancellation, CacheLease>{};
  final gates = <RangeCancellation, OriginBudgetGate>{};
  void Function(int bytes)? onOriginReceived;
}

import 'dart:async';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'cache_backend.dart';
import 'cache_index.dart';
import 'cache_key.dart';
import 'cache_lease.dart';
import 'cache_policy.dart';
import 'remote_playback_descriptor.dart';

typedef CacheStats = ({int bytes, int pendingDeleteBytes, int maxBytes});

/// One instance per app, across account scopes. No network or platform imports.
final class MediaCacheManager {
  MediaCacheManager(this._backend, this._policy, {DateTime Function()? now})
    : _now = now ?? DateTime.now;

  final CacheBackend _backend;
  CachePolicy _policy;
  final DateTime Function() _now;
  final _leases = <CacheLease>{};
  final _revoked = <String>{};
  final _invalid = <CacheKey>{};
  final _pending = <CacheKey>{};
  Future<void> _tail = Future.value();
  bool _initialized = false;
  bool _closed = false;
  int _epoch = 0;

  Future<T> _serial<T>(Future<T> Function() work) {
    final result = _tail.then((_) async {
      if (_closed) throw StateError('Cache manager closed');
      if (!_initialized) {
        await _backend.recover();
        for (final entry in await _backend.entries()) {
          if (entry.pendingDelete) await _backend.delete(entry.id);
        }
        _initialized = true;
      }
      return work();
    });
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  bool _allowed(RemotePlaybackDescriptor d) =>
      !_revoked.contains(d.key.scope) &&
      !_invalid.contains(d.key) &&
      d.expiresAt.isAfter(_now());

  /// Authorization is required on every open, even if all chunks exist.
  /// The callback must verify the current profile, consent and remote version.
  Future<CacheLease?> open(
    RemotePlaybackDescriptor descriptor,
    Future<bool> Function(RemotePlaybackDescriptor) authorize,
  ) async {
    final epoch = await _serial(() async => _epoch);
    if (!await authorize(descriptor)) return null;
    return _serial(() async {
      if (epoch != _epoch ||
          !_allowed(descriptor) ||
          !_policy.enabled ||
          _pending.contains(descriptor.key)) {
        return null;
      }
      await _trim();
      final lease = CacheLease(descriptor);
      _leases.add(lease);
      return lease;
    });
  }

  Future<void> initialize() => _serial(() async {});

  int get chunkBytes => _policy.chunkBytes;

  Future<void> validateLease(CacheLease lease) =>
      _serial(() async => _requireLease(lease));

  int _charge(int payloadBytes) {
    final backend = _backend;
    return backend is CacheAccounting
        ? (backend as CacheAccounting).charge(payloadBytes)
        : payloadBytes;
  }

  bool _pinned(CacheKey key) =>
      _leases.any((lease) => lease.descriptor.key == key);

  void _requireLease(CacheLease lease) {
    if (!_leases.contains(lease) || !_allowed(lease.descriptor)) {
      throw StateError('Cache lease not authorized');
    }
  }

  ChunkId _chunk(CacheLease lease, int index) {
    _requireLease(lease);
    if (index < 0 ||
        index >=
            (lease.descriptor.byteLength + _policy.chunkBytes - 1) ~/
                _policy.chunkBytes) {
      throw RangeError('Invalid chunk index');
    }
    return (
      key: lease.descriptor.key,
      chunkBytes: _policy.chunkBytes,
      index: index,
    );
  }

  int _length(CacheLease lease, ChunkId id) {
    final remaining = lease.descriptor.byteLength - id.index * id.chunkBytes;
    return remaining < id.chunkBytes ? remaining : id.chunkBytes;
  }

  Future<Uint8List?> readChunk(CacheLease lease, int index) =>
      _serial(() async {
        final id = _chunk(lease, index);
        final entries = await _backend.entries();
        final matches = entries.where((e) => e.id == id);
        if (matches.isEmpty) return null;
        final entry = matches.first;
        final bytes = await _backend.read(id);
        if (bytes == null ||
            bytes.length != _length(lease, id) ||
            bytes.length != entry.length ||
            sha256.convert(bytes).toString() != entry.digest) {
          await _backend.delete(id);
          return null;
        }
        await _backend.update(entry.copyWith(lastAccess: _now()));
        _requireLease(lease);
        return Uint8List.fromList(bytes);
      });

  /// Stores an already validated origin chunk. Origin authentication, HTTP
  /// validation, cancellation and transient .part reservations belong to WP-31.2.
  Future<bool> writeChunk(CacheLease lease, int index, Uint8List bytes) {
    final payload = Uint8List.fromList(bytes);
    return _serial(() async {
      final id = _chunk(lease, index);
      if (payload.length != _length(lease, id)) {
        throw ArgumentError('Unexpected chunk length');
      }
      if (!_policy.enabled ||
          _pending.contains(id.key) ||
          _charge(payload.length) > _policy.maxBytes) {
        return false;
      }
      final existing = (await _backend.entries()).where((e) => e.id == id);
      if (existing.isNotEmpty) {
        final old = existing.first;
        final cached = await _backend.read(id);
        if (cached != null &&
            cached.length == old.length &&
            cached.length == payload.length &&
            sha256.convert(cached).toString() == old.digest) {
          if (old.digest != sha256.convert(payload).toString()) {
            throw StateError('Conflicting bytes for immutable media version');
          }
          await _backend.update(old.copyWith(lastAccess: _now()));
          return true;
        }
        await _backend.delete(id);
      }
      await _trim(reserve: _charge(payload.length));
      if (await _bytes() + _charge(payload.length) > _policy.maxBytes) {
        return false;
      }
      // Revalidate after asynchronous I/O.
      _requireLease(lease);
      await _backend.put(
        CacheEntry(
          id: id,
          length: payload.length,
          digest: sha256.convert(payload).toString(),
          lastAccess: _now(),
        ),
        payload,
      );
      await _verifyComplete(lease);
      return true;
    });
  }

  /// Validate the full immutable version once all chunks are present.
  Future<void> _verifyComplete(CacheLease lease) async {
    final d = lease.descriptor;
    final count = (d.byteLength + _policy.chunkBytes - 1) ~/ _policy.chunkBytes;
    final entries = {
      for (final e in await _backend.entries())
        if (e.id.key == d.key && e.id.chunkBytes == _policy.chunkBytes)
          e.id.index: e,
    };
    if (entries.length != count) return;
    Stream<List<int>> verifiedBytes() async* {
      for (var i = 0; i < count; i++) {
        final entry = entries[i];
        if (entry == null) throw const FormatException('Missing cache chunk');
        final bytes = await _backend.read(entry.id);
        if (bytes == null ||
            bytes.length != _length(lease, entry.id) ||
            sha256.convert(bytes).toString() != entry.digest) {
          throw const FormatException('Corrupt cache chunk');
        }
        yield bytes;
      }
    }

    try {
      final digest = await sha256.bind(verifiedBytes()).first;
      if (digest.toString() != d.sha256) {
        throw const FormatException('Complete media digest mismatch');
      }
    } on FormatException {
      _invalid.add(d.key);
      _leases.removeWhere((l) => l.descriptor.key == d.key);
      await _journal?.beginVersionCleanup(d.key);
      await _clearWhere((key) => key == d.key);
      await _journal?.finishVersionCleanup(d.key);
      rethrow;
    }
  }

  Future<int> _bytes() async => (await _backend.entries()).fold<int>(
    0,
    (sum, e) => sum + _charge(e.length),
  );

  Future<void> _trim({int reserve = 0}) async {
    final cutoff = _now().subtract(_policy.ttl);
    final entries = await _backend.entries();
    entries.sort((a, b) {
      final order = a.lastAccess.compareTo(b.lastAccess);
      return order != 0 ? order : a.id.key.value.compareTo(b.id.key.value);
    });
    var used = entries.fold<int>(0, (sum, e) => sum + _charge(e.length));
    for (final entry in entries) {
      if (_pinned(entry.id.key)) continue;
      if (entry.pendingDelete ||
          !entry.lastAccess.isAfter(cutoff) ||
          used + reserve > _policy.maxBytes) {
        await _backend.delete(entry.id);
        used -= _charge(entry.length);
      }
    }
  }

  Future<void> trim() => _serial(() => _trim());

  Future<void> setPolicy(CachePolicy policy) => _serial(() async {
    if (policy.chunkBytes != _policy.chunkBytes) {
      throw ArgumentError('Chunk size is fixed for a manager lifetime');
    }
    _policy = policy;
    await _trim();
  });

  Future<void> _clearWhere(bool Function(CacheKey) predicate) async {
    for (final lease in _leases) {
      if (predicate(lease.descriptor.key)) _pending.add(lease.descriptor.key);
    }
    for (final entry in await _backend.entries()) {
      final key = entry.id.key;
      if (!predicate(key)) continue;
      await _backend.update(entry.copyWith(pendingDelete: true));
      if (_pinned(key)) {
        _pending.add(key);
      } else {
        await _backend.delete(entry.id);
      }
    }
  }

  /// Manual cache clear: active sources survive until release, no new writes.
  Future<void> clear(String profileId) => _serial(() async {
    _epoch++;
    final scope = CacheKey.scopeFor(profileId);
    await _clearWhere((key) => key.scope == scope);
  });

  /// Revocation is different from manual clear: old leases immediately fail.
  /// The caller must stop playback before invoking this account-change hook.
  CacheCleanupJournal? get _journal {
    final backend = _backend;
    return backend is CacheCleanupJournal
        ? backend as CacheCleanupJournal
        : null;
  }

  /// Reactivation is only called by the account gateway after a fresh
  /// authorized open. A failed prior cleanup is retried before unblocking.
  Future<void> reactivateScope(String profileId) => _serial(() async {
    final scope = CacheKey.scopeFor(profileId);
    if (!_revoked.contains(scope)) return;
    await _journal?.beginScopeCleanup(scope);
    await _clearWhere((key) => key.scope == scope);
    await _journal?.finishScopeCleanup(scope);
    _revoked.remove(scope);
    _invalid.removeWhere((key) => key.scope == scope);
    _epoch++;
  });

  Future<void> revokeScope(String profileId) => _serial(() async {
    _epoch++;
    final scope = CacheKey.scopeFor(profileId);
    _revoked.add(scope);
    _leases.removeWhere((lease) => lease.descriptor.key.scope == scope);
    _pending.removeWhere((key) => key.scope == scope);
    await _journal?.beginScopeCleanup(scope);
    await _clearWhere((key) => key.scope == scope);
    await _journal?.finishScopeCleanup(scope);
  });

  /// Invalidate one explicitly identified old media version.
  Future<void> invalidate(CacheKey key) => _serial(() async {
    _epoch++;
    _invalid.add(key);
    _leases.removeWhere((lease) => lease.descriptor.key == key);
    _pending.remove(key);
    await _journal?.beginVersionCleanup(key);
    await _clearWhere((candidate) => candidate == key);
    await _journal?.finishVersionCleanup(key);
  });

  Future<void> release(CacheLease lease) => _serial(() async {
    if (!_leases.remove(lease)) return;
    final key = lease.descriptor.key;
    if (!_pinned(key) && _pending.contains(key)) {
      await _clearWhere((candidate) => candidate == key);
      _pending.remove(key);
    }
    await _trim();
  });

  Future<CacheStats> stats() => _serial(() async {
    final entries = await _backend.entries();
    return (
      bytes: entries.fold<int>(0, (sum, e) => sum + _charge(e.length)),
      pendingDeleteBytes: entries
          .where((e) => e.pendingDelete)
          .fold<int>(0, (sum, e) => sum + _charge(e.length)),
      maxBytes: _policy.maxBytes,
    );
  });

  /// Normal close retains valid entries; pending deletes are finished.
  Future<void> close() => _serial(() async {
    _epoch++;
    _leases.clear();
    await _clearWhere(_pending.contains);
    _pending.clear();
    await _trim();
    _closed = true;
  });
}

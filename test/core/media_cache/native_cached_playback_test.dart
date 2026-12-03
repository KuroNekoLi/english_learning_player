import 'dart:async';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:english_learning_player/core/audio/just_audio_player_port.dart';
import 'package:english_learning_player/core/media_cache/cache_factory_native.dart';
import 'package:english_learning_player/core/media_cache/cache_policy.dart';
import 'package:english_learning_player/core/media_cache/media_cache_manager.dart';
import 'package:english_learning_player/core/media_cache/media_cache_playback_gateway.dart';
import 'package:english_learning_player/core/media_cache/native_cache_playback_gateway.dart';
import 'package:english_learning_player/core/media_cache/native_cached_playback.dart';
import 'package:english_learning_player/core/media_cache/loopback_media_gateway.dart';
import 'package:english_learning_player/core/media_cache/native_range_reader.dart';
import 'package:english_learning_player/core/media_cache/range_fetcher.dart';
import 'package:english_learning_player/core/media_cache/remote_playback_descriptor.dart';
import 'package:english_learning_player/core/sync/sync_contracts.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../fakes/fake_cache_backend.dart';

void main() {
  final bytes = Uint8List.fromList(List.generate(12, (i) => i));
  late DateTime now;
  late MediaCacheManager manager;
  late NativeMediaCache cache;
  late NativeCachePlaybackGateway gateway;
  late _FixtureFetcher fetcher;
  late bool allowed;
  late int refreshes;

  RemotePlaybackDescriptor descriptor({
    String signature = 'initial',
    String profile = 'owner',
    String? hash,
    Duration lifetime = const Duration(hours: 1),
  }) => RemotePlaybackDescriptor(
    profileId: profile,
    cloudUid: 'owner',
    materialId: 'lesson',
    sha256: hash ?? sha256.convert(bytes).toString(),
    byteLength: bytes.length,
    mediaType: 'audio/mp4',
    storagePath: 'fixture',
    uri: Uri.https('storage.googleapis.com', '/bucket/fixture', {
      'sig': signature,
    }),
    expiresAt: now.add(lifetime),
  );
  Future<bool> current(RemotePlaybackDescriptor _) async => allowed;
  Future<RemotePlaybackDescriptor?> refresh(RemotePlaybackDescriptor d) async {
    refreshes++;
    return descriptor(signature: 'renewed', profile: d.profileId);
  }

  Future<List<int>> read(NativeCachedPlayback source, int start, int end) =>
      source
          .read(start, end)
          .fold<List<int>>([], (all, part) => all..addAll(part));
  Future<NativeCachedPlayback> source({
    RemotePlaybackDescriptor? d,
    Future<RemotePlaybackDescriptor?> Function(RemotePlaybackDescriptor)? renew,
    void Function()? unsupported,
  }) async {
    final lease = (await manager.open(d ?? descriptor(), current))!;
    return NativeCachedPlayback(
      cache,
      lease,
      isCurrent: current,
      refresh: renew ?? refresh,
      onUnsupported: unsupported ?? () {},
      now: () => now,
    );
  }

  setUp(() {
    now = DateTime.utc(2026, 12, 1);
    manager = MediaCacheManager(
      FakeCacheBackend(),
      CachePolicy(maxBytes: 1024, chunkBytes: 4),
      now: () => now,
    );
    fetcher = _FixtureFetcher(bytes);
    cache = NativeMediaCache(manager, NativeRangeReader(manager, fetcher));
    gateway = NativeCachePlaybackGateway(() async => cache);
    allowed = true;
    refreshes = 0;
  });
  tearDown(() async {
    await cache.close();
  });

  test('prefetch caches only first chunk, foreground reuses with fresh authorization', () async {
    now = DateTime.now().toUtc();
    final token = PrewarmCancellation();
    var reserved = 0;
    final d = descriptor();
    expect(
      await gateway.prefetchFirstChunk(
        d,
        isCurrent: current,
        cancellation: token,
        reserve: (bytes) {
          reserved += bytes;
          return true;
        },
      ),
      4,
    );
    expect(reserved, 4);
    expect(fetcher.signatures, ['initial']);
    expect(gateway.hasActiveSource(d.profileId), isFalse);
    // Cached bytes do not bypass fresh authorization.
    allowed = false;
    await expectLater(
      gateway.open(d, isCurrent: current, refresh: refresh),
      throwsStateError,
    );
    allowed = true;
    final opened = await gateway.open(
      descriptor(signature: 'fresh'),
      isCurrent: current,
      refresh: refresh,
    );
    final source =
        (opened.rangeSource! as LoopbackMediaGateway).source
            as NativeCachedPlayback;
    expect(await read(source, 0, 4), bytes.sublist(0, 4));
    expect(fetcher.signatures, ['initial']);
    expect(await read(source, 4, 8), bytes.sublist(4, 8));
    expect(fetcher.signatures, ['initial', 'fresh']);
    await opened.release!();
  });

  test(
    'prefetch refuses revoked, expired, denied and over-budget work',
    () async {
      final token = PrewarmCancellation();
      Future<int> run(RemotePlaybackDescriptor d, {bool budget = true}) =>
          gateway.prefetchFirstChunk(
            d,
            isCurrent: current,
            cancellation: token,
            reserve: (_) => budget,
          );
      allowed = false;
      expect(await run(descriptor()), 0);
      allowed = true;
      expect(await run(descriptor(lifetime: Duration.zero)), 0);
      await expectLater(
        run(descriptor(), budget: false),
        throwsA(isA<RangeFetchException>()),
      );
      await gateway.revokeProfile('owner');
      expect(await run(descriptor()), 0);
      expect(fetcher.signatures, isEmpty);
    },
  );

  test('default flag is off', () {
    expect(nativeStreamingCacheEnabled, isFalse);
  });

  test(
    'just_audio response range and whole response match byte semantics',
    () async {
      final cached = await source();
      final adapter = CacheStreamAudioSource(cached);
      final partial = await adapter.request(2, 7);
      expect(partial.sourceLength, 12);
      expect(partial.offset, 2);
      expect(partial.contentLength, 5);
      expect(partial.contentType, 'audio/mp4');
      expect(
        await partial.stream.expand((v) => v).toList(),
        bytes.sublist(2, 7),
      );
      final whole = await adapter.request();
      expect(whole.sourceLength, isNull);
      expect(whole.offset, isNull);
      expect(whole.contentLength, 12);
      expect(await whole.stream.expand((v) => v).toList(), bytes);
      expect(fetcher.signatures.length, 3);
      await cached.close();
    },
  );

  test(
    'renew expired descriptor before cache hit, same version reused',
    () async {
      final cached = await source(
        d: descriptor(lifetime: const Duration(seconds: 20)),
      );
      expect(await read(cached, 0, 4), bytes.sublist(0, 4));
      now = now.add(const Duration(seconds: 21));
      expect(await read(cached, 0, 4), bytes.sublist(0, 4));
      expect(refreshes, 1);
      expect(fetcher.signatures, ['initial']);
      await cached.close();
    },
  );

  test('403 retries exactly once with new URL on same version', () async {
    final cached = await source();
    fetcher.rejectInitial = true;
    expect(await read(cached, 0, 4), bytes.sublist(0, 4));
    expect(refreshes, 1);
    expect(fetcher.signatures, ['initial', 'renewed']);
    expect(await cached.fallbackUri(), isNull);
    await cached.close();
  });

  test('second denial does not retry indefinitely or fallback', () async {
    final cached = await source();
    fetcher.failure = RangeFailure.unauthorized;
    await expectLater(read(cached, 0, 4), throwsA(isA<RangeFetchException>()));
    expect(refreshes, 1);
    expect(fetcher.signatures.length, 2);
    expect((await manager.stats()).bytes, 0);
    await expectLater(cached.validate(), throwsA(isA<RangeFetchException>()));
    expect(await cached.fallbackUri(), isNull);
    await cached.close();
  });

  test(
    'changed version during renewal invalidates old cache and refuses direct',
    () async {
      final cached = await source(
        renew: (_) async => descriptor(hash: List.filled(64, 'a').join()),
      );
      await read(cached, 0, 4);
      fetcher.rejectInitial = true;
      await expectLater(
        read(cached, 4, 8),
        throwsA(isA<RangeFetchException>()),
      );
      expect((await manager.stats()).bytes, 0);
      expect(await cached.fallbackUri(), isNull);
      await cached.close();
    },
  );

  test('server authorization rejection during refresh fails closed', () async {
    final cached = await source(
      renew: (_) async {
        throw const SyncFailure(SyncFailureKind.permissionDenied, 'denied');
      },
    );
    await read(cached, 0, 4);
    fetcher.rejectInitial = true;
    await expectLater(read(cached, 4, 8), throwsA(isA<SyncFailure>()));
    expect((await manager.stats()).bytes, 0);
    expect(await cached.fallbackUri(), isNull);
    await cached.close();
  });

  test(
    'unsupported Range allows fresh direct fallback and next authorized open',
    () async {
      final opened = await gateway.open(
        descriptor(),
        isCurrent: current,
        refresh: refresh,
      );
      final cached =
          (opened.rangeSource! as LoopbackMediaGateway).source
              as NativeCachedPlayback;
      fetcher.failure = RangeFailure.unsupported;
      // Error occurs before the proxy starts writing response headers.
      await expectLater(
        CacheStreamAudioSource(cached).request(0, 4),
        throwsA(isA<RangeFetchException>()),
      );
      expect((await cached.fallbackUri())?.queryParameters['sig'], 'renewed');
      final next = await gateway.open(
        descriptor(signature: 'fresh'),
        isCurrent: current,
        refresh: refresh,
      );
      expect(next.rangeSource, isNull);
      expect(next.uri.queryParameters['sig'], 'fresh');
      await opened.release?.call();
      await next.release?.call();
      expect(gateway.hasActiveSource('owner'), isFalse);
    },
  );

  test('revocation between preflight and proxy body never returns prefetched bytes', () async {
    final opened = await gateway.open(
      descriptor(),
      isCurrent: current,
      refresh: refresh,
    );
    final cached =
        (opened.rangeSource! as LoopbackMediaGateway).source
            as NativeCachedPlayback;
    final response = await CacheStreamAudioSource(cached).request(0, 4);
    allowed = false;
    await gateway.revokeProfile('owner');
    await expectLater(
      response.stream.toList(),
      throwsA(isA<RangeFetchException>()),
    );
    expect((await manager.stats()).bytes, 0);
    expect(gateway.hasActiveSource('owner'), isFalse);
    // Subsequent fresh authorization can reactivate the profile, not old leases.
    allowed = true;
    final next = await gateway.open(
      descriptor(signature: 'new-session'),
      isCurrent: current,
      refresh: refresh,
    );
    expect(next.rangeSource, isNotNull);
    await expectLater(read(cached, 0, 4), throwsA(isA<RangeFetchException>()));
    await next.release?.call();
  });

  test(
    'same version reuses idle budget, concurrent sources isolate control',
    () async {
      final first = await gateway.open(
        descriptor(),
        isCurrent: current,
        refresh: refresh,
      );
      final initial = first.rangeSource! as LoopbackMediaGateway;
      final concurrent = await gateway.open(
        descriptor(),
        isCurrent: current,
        refresh: refresh,
      );
      final other = concurrent.rangeSource! as LoopbackMediaGateway;
      expect(other.budget, isNot(same(initial.budget)));
      await concurrent.release?.call();
      await first.release?.call();
      final reopened = await gateway.open(
        descriptor(),
        isCurrent: current,
        refresh: refresh,
      );
      expect(
        (reopened.rangeSource! as LoopbackMediaGateway).budget,
        same(initial.budget),
      );
      await reopened.release?.call();
      await gateway.revokeProfile('owner');
      final fresh = await gateway.open(
        descriptor(),
        isCurrent: current,
        refresh: refresh,
      );
      expect(
        (fresh.rangeSource! as LoopbackMediaGateway).budget,
        isNot(same(initial.budget)),
      );
      await fresh.release?.call();
    },
  );

  test('pending open cannot survive account revocation', () async {
    final entered = Completer<void>();
    final gate = Completer<bool>();
    final pending = gateway.open(
      descriptor(),
      isCurrent: (_) {
        entered.complete();
        return gate.future;
      },
      refresh: refresh,
    );
    await entered.future;
    final assertion = expectLater(pending, throwsStateError);
    await gateway.revokeProfile('owner');
    gate.complete(true);
    await assertion;
    expect(gateway.hasActiveSource('owner'), isFalse);
  });
}

final class _FixtureFetcher implements RangeFetcher {
  _FixtureFetcher(this.data);
  final Uint8List data;
  final signatures = <String?>[];
  bool rejectInitial = false;
  RangeFailure? failure;
  @override
  Future<Uint8List> fetch(
    RemotePlaybackDescriptor d,
    int start,
    int end,
    RangeCancellation cancellation,
  ) async {
    cancellation.check();
    final signature = d.uri.queryParameters['sig'];
    signatures.add(signature);
    if (failure != null) throw RangeFetchException(failure!);
    if (rejectInitial && signature == 'initial') {
      throw const RangeFetchException(RangeFailure.unauthorized);
    }
    return data.sublist(start, end);
  }
}

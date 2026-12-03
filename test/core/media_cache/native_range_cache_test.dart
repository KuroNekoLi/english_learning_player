import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:english_learning_player/core/media_cache/cache_policy.dart';
import 'package:english_learning_player/core/media_cache/cache_lease.dart';
import 'package:english_learning_player/core/media_cache/media_cache_manager.dart';
import 'package:english_learning_player/core/media_cache/native_cache_backend.dart';
import 'package:english_learning_player/core/media_cache/native_range_reader.dart';
import 'package:english_learning_player/core/media_cache/range_fetcher.dart';
import 'package:english_learning_player/core/media_cache/remote_playback_descriptor.dart';

void main() {
  final data = Uint8List.fromList(List.generate(18, (i) => i));
  late Directory root;
  late HttpServer server;
  late MediaCacheManager manager;
  late NativeRangeReader reader;
  late List<String> ranges;
  late List<int> ports;
  late String mode;
  Completer<void>? heldRequest, heldRelease;
  late RemotePlaybackDescriptor descriptor;

  MediaCacheManager create({int max = 1024 * 1024}) => MediaCacheManager(
    NativeCacheBackend(root),
    CachePolicy(maxBytes: max, chunkBytes: 4),
  );
  Future<CacheLease> open() async =>
      (await manager.open(descriptor, (_) async => true))!;
  Future<List<int>> collect(Stream<Uint8List> stream) =>
      stream.fold<List<int>>([], (all, part) => all..addAll(part));

  setUp(() async {
    root = await Directory.systemTemp.createTemp('elp-range-test-');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    ranges = [];
    ports = [];
    mode = 'valid';
    heldRequest = null;
    heldRelease = null;
    server.listen((req) async {
      final range = req.headers.value('range')!;
      ranges.add(range);
      ports.add(req.connectionInfo!.remotePort);
      final match = RegExp(r'bytes=(\d+)-(\d+)').firstMatch(range)!;
      final start = int.parse(match[1]!);
      final end = int.parse(match[2]!);
      if (start == 0 && heldRelease != null) {
        heldRequest!.complete();
        await heldRelease!.future;
      }
      final res = req.response;
      if (mode == 'full') {
        res.statusCode = 200;
        res.add(data);
      } else if (mode == 'denied') {
        res.statusCode = 403;
      } else if (mode == 'invalidRange') {
        res.statusCode = 416;
      } else {
        res.statusCode = 206;
        res.headers.set(
          'content-range',
          'bytes $start-$end/${mode == 'wrongTotal' ? 999 : data.length}',
        );
        res.headers.contentType = ContentType('audio', 'mp4');
        if (mode == 'compressed') res.headers.set('content-encoding', 'gzip');
        final payload = data.sublist(start, mode == 'short' ? end : end + 1);
        res.contentLength = payload.length;
        res.add(payload);
      }
      try {
        await res.close();
      } on Exception {
        /* Client can abort. */
      }
    });
    descriptor = RemotePlaybackDescriptor(
      profileId: 'profile',
      cloudUid: 'owner',
      materialId: 'lesson',
      sha256: sha256.convert(data).toString(),
      byteLength: data.length,
      mediaType: 'audio/mp4',
      storagePath: 'fixture',
      uri: Uri.parse('https://storage.googleapis.com/bucket/fixture'),
      expiresAt: DateTime.now().add(const Duration(hours: 1)),
    );
    manager = create();
    reader = NativeRangeReader(
      manager,
      NativeRangeFetcher.loopbackFixture(
        Uri.parse('http://127.0.0.1:${server.port}/audio'),
      ),
    );
  });

  tearDown(() async {
    reader.close();
    await server.close(force: true);
    await root.delete(recursive: true);
  });

  test(
    'successive ranges reuse socket, cancelling a completed token is harmless',
    () async {
      final fetch = NativeRangeFetcher.loopbackFixture(
        Uri(scheme: 'http', host: '127.0.0.1', port: server.port),
      );
      addTearDown(fetch.close);
      final first = RangeCancellation();
      expect(await fetch.fetch(descriptor, 0, 4, first), data.sublist(0, 4));
      first.cancel();
      expect(
        await fetch.fetch(descriptor, 4, 8, RangeCancellation()),
        data.sublist(4, 8),
      );
      expect(ports.toSet(), hasLength(1));
      fetch.revokeProfile(descriptor.profileId);
      expect(
        await fetch.fetch(descriptor, 8, 12, RangeCancellation()),
        data.sublist(8, 12),
      );
      expect(ports.toSet(), hasLength(2));
    },
  );

  test(
    'cancelling an active pooled client does not close another request',
    () async {
      final fetch = NativeRangeFetcher.loopbackFixture(
        Uri(scheme: 'http', host: '127.0.0.1', port: server.port),
      );
      addTearDown(fetch.close);
      heldRequest = Completer<void>();
      heldRelease = Completer<void>();
      final cancellation = RangeCancellation();
      final pending = fetch.fetch(descriptor, 0, 4, cancellation);
      final cancelled = expectLater(
        pending,
        throwsA(
          isA<RangeFetchException>().having(
            (e) => e.failure,
            'failure',
            RangeFailure.cancelled,
          ),
        ),
      );
      await heldRequest!.future;
      try {
        final other = fetch.fetch(descriptor, 4, 8, RangeCancellation());
        cancellation.cancel();
        await cancelled.timeout(const Duration(seconds: 2));
        expect(await other, data.sublist(4, 8));
        expect(ports.toSet(), hasLength(2));
        await fetch.fetch(descriptor, 8, 12, RangeCancellation());
        expect(ports[2], ports[1]);
      } finally {
        heldRelease!.complete();
      }
    },
  );

  test(
    'failed response discards client; next range uses a fresh connection',
    () async {
      final fetch = NativeRangeFetcher.loopbackFixture(
        Uri(scheme: 'http', host: '127.0.0.1', port: server.port),
      );
      addTearDown(fetch.close);
      mode = 'denied';
      await expectLater(
        fetch.fetch(descriptor, 0, 4, RangeCancellation()),
        throwsA(isA<RangeFetchException>()),
      );
      mode = 'valid';
      expect(
        await fetch.fetch(descriptor, 0, 4, RangeCancellation()),
        data.sublist(0, 4),
      );
      expect(ports.toSet(), hasLength(2));
    },
  );

  test('different profiles never share idle client', () async {
    final fetch = NativeRangeFetcher.loopbackFixture(
      Uri(scheme: 'http', host: '127.0.0.1', port: server.port),
    );
    addTearDown(fetch.close);
    final other = RemotePlaybackDescriptor(
      profileId: 'other',
      cloudUid: descriptor.cloudUid,
      materialId: descriptor.materialId,
      sha256: descriptor.sha256,
      byteLength: descriptor.byteLength,
      mediaType: descriptor.mediaType,
      storagePath: descriptor.storagePath,
      uri: descriptor.uri,
      expiresAt: descriptor.expiresAt,
    );
    await fetch.fetch(descriptor, 0, 4, RangeCancellation());
    await fetch.fetch(other, 0, 4, RangeCancellation());
    await fetch.fetch(descriptor, 4, 8, RangeCancellation());
    expect(ports[0], isNot(ports[1]));
    expect(ports[2], ports[0]);
  });

  test(
    'external HTTP cancellation releases budget even when consumer is waiting',
    () async {
      final lease = await open();
      final cancellation = RangeCancellation();
      final entered = Completer<void>();
      final ended = Completer<void>();
      final result = collect(
        reader.readRange(
          lease,
          0,
          4,
          cancellation: cancellation,
          beforeFetch: (bytes, token) async {
            entered.complete();
            await token.whenCancelled;
            ended.complete();
            token.check();
          },
        ),
      );
      await entered.future;
      cancellation.cancel();
      await ended.future.timeout(const Duration(seconds: 2));
      expect(await result.timeout(const Duration(seconds: 2)), isEmpty);
      expect(ranges, isEmpty);
    },
  );

  test('origin budget charges a single-flight miss, not disk hits', () async {
    final lease = await open();
    var charged = 0;
    Future<void> charge(int bytes, RangeCancellation cancellation) async {
      cancellation.check();
      charged += bytes;
    }

    final result = await Future.wait([
      collect(reader.readRange(lease, 0, 4, beforeFetch: charge)),
      collect(reader.readRange(lease, 1, 3, beforeFetch: charge)),
    ]);
    expect(result, [data.sublist(0, 4), data.sublist(1, 3)]);
    expect(charged, 4);
    expect(ranges, ['bytes=0-3']);
    expect(
      await collect(reader.readRange(lease, 0, 4, beforeFetch: charge)),
      data.sublist(0, 4),
    );
    expect(charged, 4);
    expect(ranges.length, 1);
  });

  test(
    'speculative budget rejection never fails foreground flight for same chunk',
    () async {
      final lease = await open();
      final gate = Completer<void>();
      final entered = Completer<void>();
      final speculative = collect(
        reader.readRange(
          lease,
          0,
          4,
          speculative: true,
          beforeFetch: (_, _) async {
            entered.complete();
            await gate.future;
            throw const RangeFetchException(RangeFailure.cancelled);
          },
        ),
      );
      final denied = expectLater(
        speculative,
        throwsA(isA<RangeFetchException>()),
      );
      await entered.future;
      final foreground = collect(reader.readRange(lease, 0, 4));
      expect(
        await foreground.timeout(const Duration(seconds: 2)),
        data.sublist(0, 4),
      );
      gate.complete();
      await denied;
      expect(ranges, ['bytes=0-3']);
    },
  );

  test('last consumer cancellation releases a blocked origin budget', () async {
    final lease = await open();
    final entered = Completer<void>();
    final ended = Completer<void>();
    final sub = reader
        .readRange(
          lease,
          0,
          4,
          beforeFetch: (bytes, cancellation) async {
            entered.complete();
            await cancellation.whenCancelled;
            ended.complete();
            cancellation.check();
          },
        )
        .listen((_) {});
    await entered.future;
    await sub.cancel();
    await ended.future.timeout(const Duration(seconds: 2));
    expect(ranges, isEmpty);
    expect((await manager.stats()).bytes, 0);
  });

  test(
    'only requested chunks; warm and restarted reads send zero origin GETs',
    () async {
      final lease = await open();
      expect(await collect(reader.readRange(lease, 5, 9)), data.sublist(5, 9));
      expect(ranges, ['bytes=4-7', 'bytes=8-11']);
      expect(
        await collect(reader.readRange(lease, 6, 10)),
        data.sublist(6, 10),
      );
      expect(ranges.length, 2);
      await manager.release(lease);
      await manager.close();
      manager = create();
      reader.close();
      reader = NativeRangeReader(
        manager,
        NativeRangeFetcher.loopbackFixture(
          Uri.parse('http://127.0.0.1:${server.port}/audio'),
        ),
      );
      expect(await manager.open(descriptor, (_) async => false), isNull);
      expect(
        await collect(reader.readRange(await open(), 5, 9)),
        data.sublist(5, 9),
      );
      expect(ranges.length, 2);
    },
  );

  test(
    'seek to tail and overlapping consumers share one origin request',
    () async {
      final lease = await open();
      final result = await Future.wait([
        collect(reader.readRange(lease, 16, 18)),
        collect(reader.readRange(lease, 17, 18)),
      ]);
      expect(result, [data.sublist(16), data.sublist(17)]);
      expect(ranges, ['bytes=16-17']);
    },
  );

  for (final entry in {
    'full': RangeFailure.unsupported,
    'denied': RangeFailure.unauthorized,
    'invalidRange': RangeFailure.invalidResponse,
    'wrongTotal': RangeFailure.invalidResponse,
    'compressed': RangeFailure.invalidResponse,
    'short': RangeFailure.invalidResponse,
  }.entries) {
    test('rejects ${entry.key} without publishing cache', () async {
      mode = entry.key;
      final lease = await open();
      await expectLater(
        collect(reader.readRange(lease, 0, 4)),
        throwsA(
          isA<RangeFetchException>().having(
            (e) => e.failure,
            'failure',
            entry.value,
          ),
        ),
      );
      expect((await manager.stats()).bytes, 0);
    });
  }

  test(
    'full coverage validates SHA256 and restarts without media requests',
    () async {
      final lease = await open();
      expect(await collect(reader.readRange(lease, 0, data.length)), data);
      expect(ranges.length, 5);
      expect(await collect(reader.readRange(lease, 0, data.length)), data);
      expect(ranges.length, 5);
    },
  );

  test(
    'bad full digest removes cached version and invalidates lease',
    () async {
      descriptor = RemotePlaybackDescriptor(
        profileId: 'profile',
        cloudUid: 'owner',
        materialId: 'lesson',
        sha256: List.filled(64, 'a').join(),
        byteLength: data.length,
        mediaType: 'audio/mp4',
        storagePath: 'fixture',
        uri: descriptor.uri,
        expiresAt: descriptor.expiresAt,
      );
      final lease = await open();
      await expectLater(
        collect(reader.readRange(lease, 0, data.length)),
        throwsFormatException,
      );
      expect((await manager.stats()).bytes, 0);
      await expectLater(manager.validateLease(lease), throwsStateError);
    },
  );

  test(
    'recovery removes orphan, .part, and missing payload; detects corruption',
    () async {
      final lease = await open();
      await collect(reader.readRange(lease, 0, 12));
      await manager.close();
      final bins =
          root
              .listSync()
              .whereType<File>()
              .where((f) => f.path.endsWith('.bin'))
              .toList()
            ..sort((a, b) => a.path.compareTo(b.path));
      await bins[0].delete();
      await bins[1].writeAsBytes([9, 9, 9, 9]);
      await File('${root.path}/orphan.bin').writeAsBytes([1]);
      await File('${root.path}/orphan.part').writeAsBytes([1]);
      manager = create();
      final next = await open();
      expect(await manager.readChunk(next, 0), isNull);
      expect(await manager.readChunk(next, 1), isNull);
      expect(await manager.readChunk(next, 2), data.sublist(8, 12));
      expect(await File('${root.path}/orphan.bin').exists(), isFalse);
      expect(await File('${root.path}/orphan.part').exists(), isFalse);
    },
  );

  test(
    'disk charge includes metadata and bypasses when pinned cap is full',
    () async {
      await manager.close();
      manager = create(max: 4100);
      final lease = await open();
      expect(await manager.writeChunk(lease, 0, data.sublist(0, 4)), isTrue);
      expect(await manager.writeChunk(lease, 1, data.sublist(4, 8)), isFalse);
      expect((await manager.stats()).bytes, 4100);
      final actual = root.listSync().whereType<File>().fold(
        0,
        (n, f) => n + f.lengthSync(),
      );
      expect(actual, lessThanOrEqualTo(4100));
    },
  );

  test('last consumer cancellation aborts outstanding fetch', () async {
    final fetcher = _BlockingFetcher();
    reader.close();
    reader = NativeRangeReader(manager, fetcher);
    final lease = await open();
    final sub = reader.readRange(lease, 0, 4).listen((_) {});
    await fetcher.started.future;
    await sub.cancel();
    await fetcher.cancelled.future.timeout(const Duration(seconds: 2));
    expect((await manager.stats()).bytes, 0);
  });

  test('cancelling one overlapping reader preserves shared fetch', () async {
    final fetcher = _BlockingFetcher();
    reader.close();
    reader = NativeRangeReader(manager, fetcher);
    final lease = await open();
    final one = reader.readRange(lease, 0, 4).listen((_) {});
    final two = collect(reader.readRange(lease, 0, 4));
    await fetcher.started.future;
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await one.cancel();
    fetcher.finish.complete(data.sublist(0, 4));
    expect(await two, data.sublist(0, 4));
    expect(fetcher.calls, 1);
    expect(fetcher.cancelled.isCompleted, isFalse);
  });

  test(
    'production endpoint validation rejects non-signed URL before HTTP',
    () async {
      final fetch = NativeRangeFetcher(bucket: 'bucket');
      await expectLater(
        fetch.fetch(descriptor, 0, 4, RangeCancellation()),
        throwsA(
          isA<RangeFetchException>().having(
            (e) => e.failure,
            'failure',
            RangeFailure.unauthorized,
          ),
        ),
      );
      expect(ranges, isEmpty);
    },
  );

  test('scope cleanup journal survives interrupted deletion', () async {
    final lease = await open();
    await collect(reader.readRange(lease, 0, 8));
    final other = RemotePlaybackDescriptor(
      profileId: 'reader',
      cloudUid: 'owner',
      materialId: 'lesson',
      sha256: descriptor.sha256,
      byteLength: data.length,
      mediaType: descriptor.mediaType,
      storagePath: descriptor.storagePath,
      uri: descriptor.uri,
      expiresAt: descriptor.expiresAt,
    );
    final readerLease = (await manager.open(other, (_) async => true))!;
    await manager.writeChunk(readerLease, 0, data.sublist(0, 4));
    await manager.close();

    final disk = NativeCacheBackend(root);
    await disk.recover();
    await disk.beginScopeCleanup(lease.descriptor.key.scope);
    manager = create();
    final next = await open();
    expect(await manager.readChunk(next, 0), isNull);
    expect(await manager.readChunk(next, 1), isNull);
    final nextReader = (await manager.open(other, (_) async => true))!;
    expect(await manager.readChunk(nextReader, 0), data.sublist(0, 4));
    expect(root.listSync().where((f) => f.path.endsWith('.cleanup')), isEmpty);
  });

  test(
    'global and per-media concurrency bounds; cancel queued readers',
    () async {
      final gate = Completer<void>();
      final fetcher = _CountingFetcher(data, gate);
      reader.close();
      reader = NativeRangeReader(
        manager,
        fetcher,
        maxGlobal: 2,
        maxPerMedia: 1,
      );
      final first = await open();
      final other = RemotePlaybackDescriptor(
        profileId: 'reader',
        cloudUid: 'owner',
        materialId: 'lesson',
        sha256: descriptor.sha256,
        byteLength: data.length,
        mediaType: descriptor.mediaType,
        storagePath: descriptor.storagePath,
        uri: descriptor.uri,
        expiresAt: descriptor.expiresAt,
      );
      final second = (await manager.open(other, (_) async => true))!;
      final a = collect(reader.readRange(first, 0, 4));
      final b = collect(reader.readRange(first, 4, 8));
      final c = collect(reader.readRange(second, 0, 4));
      await fetcher.twoStarted.future.timeout(const Duration(seconds: 3));
      final queued = reader.readRange(second, 8, 12).listen((_) {});
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await queued.cancel();
      gate.complete();
      expect(await Future.wait([a, b, c]), [
        data.sublist(0, 4),
        data.sublist(4, 8),
        data.sublist(0, 4),
      ]);
      expect(fetcher.calls, 3);
      expect(fetcher.peak, 2);
      expect(fetcher.peakPerMedia, 1);
    },
  );
}

final class _BlockingFetcher implements RangeFetcher {
  final started = Completer<void>();
  final cancelled = Completer<void>();
  final finish = Completer<Uint8List>();
  int calls = 0;
  @override
  Future<Uint8List> fetch(
    RemotePlaybackDescriptor d,
    int start,
    int end,
    RangeCancellation token,
  ) {
    calls++;
    if (!started.isCompleted) started.complete();
    return Future.any([
      finish.future,
      token.whenCancelled.then<Uint8List>((_) {
        if (!cancelled.isCompleted) cancelled.complete();
        throw const RangeFetchException(RangeFailure.cancelled);
      }),
    ]);
  }
}

final class _CountingFetcher implements RangeFetcher {
  _CountingFetcher(this.data, this.gate);
  final Uint8List data;
  final Completer<void> gate;
  final twoStarted = Completer<void>();
  final counts = <String, int>{};
  int calls = 0, active = 0, peak = 0, peakPerMedia = 0;
  @override
  Future<Uint8List> fetch(
    RemotePlaybackDescriptor d,
    int start,
    int end,
    RangeCancellation token,
  ) async {
    calls++;
    active++;
    final key = d.key.value;
    counts[key] = (counts[key] ?? 0) + 1;
    if (active > peak) peak = active;
    if (counts[key]! > peakPerMedia) peakPerMedia = counts[key]!;
    if (active == 2 && !twoStarted.isCompleted) twoStarted.complete();
    try {
      await Future.any([gate.future, token.whenCancelled]);
      token.check();
      return data.sublist(start, end);
    } finally {
      active--;
      counts[key] = counts[key]! - 1;
    }
  }
}

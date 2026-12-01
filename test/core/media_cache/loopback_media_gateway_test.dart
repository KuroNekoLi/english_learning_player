import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:english_learning_player/core/audio/audio_engine.dart';
import 'package:english_learning_player/core/media_cache/adaptive_prefetch_budget.dart';
import 'package:english_learning_player/core/media_cache/loopback_media_gateway.dart';
import 'package:english_learning_player/core/media_cache/range_fetcher.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('range parser handles full, open, suffix, clamped and invalid', () {
    expect(parseMediaRange(null, 12), (0, 12));
    expect(parseMediaRange('bytes=4-', 12), (4, 12));
    expect(parseMediaRange('bytes=-5', 12), (7, 12));
    expect(parseMediaRange('bytes=4-99', 12), (4, 12));
    for (final bad in [
      'bytes=12-',
      'bytes=-0',
      'bytes=7-2',
      'bytes=0-1,4-5',
      'bytes=-',
      'items=1-2',
    ]) {
      expect(parseMediaRange(bad, 12), isNull);
    }
  });

  test(
    'budget shares burst, adapts to speed and stops replenishing while paused',
    () async {
      var clock = Duration.zero;
      final cancel = RangeCancellation();
      final budget = AdaptivePrefetchBudget(
        burstBytes: 100,
        initialBytesPerSecond: 100,
        minBytesPerSecond: 10,
        maxBytesPerSecond: 1000,
        elapsed: () => clock,
        sleep: (d) async {
          clock += d;
        },
      );
      Future<void> take(int n) =>
          budget.acquire(n, cancel.whenCancelled, () => cancel.cancelled);
      await take(100);
      await take(50);
      expect(clock.inMilliseconds, greaterThanOrEqualTo(500));
      budget.configure(bytes: 1000, duration: const Duration(seconds: 10));
      expect(budget.rate, 300);
      budget.setSpeed(2);
      expect(budget.rate, 600);
      budget.setPlaying(false);
      final wait = budget.acquire(
        100,
        cancel.whenCancelled,
        () => cancel.cancelled,
      );
      cancel.cancel();
      await expectLater(wait, throwsStateError);
    },
  );

  test(
    'back seek and reopen preserve credits; distant seek grants limited credit',
    () async {
      var clock = Duration.zero;
      final budget = AdaptivePrefetchBudget(elapsed: () => clock);
      final cancellation = RangeCancellation();
      Future<void> take(int bytes) => budget.acquire(
        bytes,
        cancellation.whenCancelled,
        () => cancellation.cancelled,
      );
      await take(budget.burstBytes);
      budget.seek(12000, 3000, 180000);
      expect(budget.availableBytes, 0);
      budget.interactive();
      expect(budget.availableBytes, 0);
      budget.seek(3000, 900000, 180000);
      expect(budget.availableBytes, 2 * 1024 * 1024);
      await take(2 * 1024 * 1024);
      budget.seek(900000, 1200000, 1000000);
      expect(budget.availableBytes, 0);
      clock += const Duration(seconds: 11);
      budget.seek(1200000, 1500000, 1250000);
      expect(budget.availableBytes, 2 * 1024 * 1024);
    },
  );

  test(
    'ahead buffer and clip stop ongoing refill outside recovery window',
    () async {
      var clock = Duration.zero;
      final budget = AdaptivePrefetchBudget(elapsed: () => clock);
      final cancellation = RangeCancellation();
      budget.setPlaying(true);
      await budget.acquire(
        budget.burstBytes,
        cancellation.whenCancelled,
        () => cancellation.cancelled,
      );
      budget.progress(0, 180000);
      clock += const Duration(seconds: 25);
      final credit = budget.availableBytes;
      clock += const Duration(seconds: 10);
      expect(budget.availableBytes, credit);
      budget.progress(150000, 180000);
      clock += const Duration(seconds: 1);
      expect(budget.availableBytes, greaterThan(credit));
      budget.clip(true);
      clock += const Duration(seconds: 25);
      final clipCredit = budget.availableBytes;
      clock += const Duration(seconds: 10);
      expect(budget.availableBytes, clipCredit);
    },
  );

  group('real loopback HTTP', () {
    late _Source source;
    late LoopbackMediaGateway gateway;
    late HttpClient client;
    setUp(() async {
      source = _Source();
      gateway = await LoopbackMediaGateway.start(source, chunkBytes: 4);
      client = HttpClient()..findProxy = (_) => 'DIRECT';
    });
    tearDown(() async {
      client.close(force: true);
      await gateway.close();
    });

    Future<(int, List<int>, HttpHeaders)> request(
      String method, {
      String? range,
      Uri? uri,
      String? origin,
    }) async {
      final req = await client.openUrl(method, uri ?? gateway.playbackUri);
      if (range != null) req.headers.set('range', range);
      if (origin != null) req.headers.set('origin', origin);
      final res = await req.close();
      final bytes = await res.fold<List<int>>([], (a, b) => a..addAll(b));
      return (res.statusCode, bytes, res.headers);
    }

    test('GET range and suffix exact bytes, HEAD reads no media', () async {
      final head = await request('HEAD', range: 'bytes=0-3');
      expect(head.$1, 206);
      expect(head.$2, isEmpty);
      expect(source.reads, 0);
      final result = await request('GET', range: 'bytes=2-6');
      expect(result.$1, 206);
      expect(result.$2, [2, 3, 4, 5, 6]);
      expect(result.$3.value('content-range'), 'bytes 2-6/12');
      expect((await request('GET', range: 'bytes=-2')).$2, [10, 11]);
      expect((await request('GET')).$2, List.generate(12, (i) => i));
    });

    test(
      'invalid range, missing capability, browser origin and method rejected',
      () async {
        expect((await request('GET', range: 'bytes=12-')).$1, 416);
        expect(
          (await request(
            'GET',
            uri: gateway.playbackUri.replace(path: '/media/wrong'),
          )).$1,
          404,
        );
        expect((await request('GET', origin: 'https://example.test')).$1, 404);
        expect((await request('POST')).$1, 405);
        expect(source.reads, 0);
      },
    );

    test('revoked source refuses GET and never redirects', () async {
      source.allowed = false;
      final result = await request('GET', range: 'bytes=0-3');
      expect(result.$1, 403);
      expect(result.$2, isEmpty);
      expect(result.$3.value('location'), isNull);
      expect(source.reads, 0);
    });

    test(
      'range-unsupported before headers returns error, not fake EOF',
      () async {
        source.unsupported = true;
        final result = await request('GET', range: 'bytes=0-3');
        expect(result.$1, 502);
        expect(result.$2, isEmpty);
      },
    );

    test(
      'clip rotation revokes previous capability without releasing source',
      () async {
        final previous = gateway.playbackUri;
        final next = await gateway.rebuildPlaybackUri();
        expect(next, isNot(previous));
        expect(next.port, previous.port);
        expect((await request('GET', uri: previous)).$1, 404);
        expect((await request('GET', uri: next, range: 'bytes=4-7')).$2, [
          4,
          5,
          6,
          7,
        ]);
      },
    );

    test('TCP peer disconnect cancels a stalled open-ended response', () async {
      await gateway.close();
      final ended = Completer<void>();
      final gate = Completer<void>();
      source.blockAfter = 4;
      source.block = gate.future;
      gateway = await LoopbackMediaGateway.start(
        source,
        chunkBytes: 4,
        diagnostic: (event) {
          if (event['event'] == 'end' &&
              event['cancelled'] == true &&
              !ended.isCompleted) {
            ended.complete();
          }
        },
      );
      final socket = await Socket.connect(
        '127.0.0.1',
        gateway.playbackUri.port,
      );
      final received = Completer<void>();
      final sub = socket.listen((bytes) {
        if (!received.isCompleted) received.complete();
      });
      try {
        socket.write(
          'GET ${gateway.playbackUri.path} HTTP/1.1\r\nHost: 127.0.0.1:${gateway.playbackUri.port}\r\nRange: bytes=0-\r\n\r\n',
        );
        await socket.flush();
        await received.future.timeout(
          const Duration(seconds: 2),
          onTimeout: () => throw StateError('no response bytes'),
        );
        await socket.close();
        await ended.future.timeout(
          const Duration(seconds: 2),
          onTimeout: () => throw StateError('no peer cancellation'),
        );
      } finally {
        gate.complete();
        socket.destroy();
        await sub.cancel();
      }
    });

    test('closing listener invalidates old capability', () async {
      final uri = gateway.playbackUri;
      await gateway.close();
      await expectLater(
        request('GET', uri: uri),
        throwsA(isA<SocketException>()),
      );
    });
  });
}

final class _Source implements MediaByteSource {
  int reads = 0;
  int? blockAfter;
  Future<void>? block;
  bool allowed = true, unsupported = false;
  @override
  int get byteLength => 12;
  @override
  String get contentType => 'audio/mp4';
  @override
  Future<void> validate() async {
    if (!allowed) throw const RangeFetchException(RangeFailure.unauthorized);
  }

  @override
  Stream<List<int>> read(int start, int endExclusive) async* {
    reads++;
    if (blockAfter != null && start >= blockAfter!) await block;
    if (unsupported) throw const RangeFetchException(RangeFailure.unsupported);
    yield Uint8List.fromList(
      List.generate(endExclusive - start, (i) => start + i),
    );
  }

  @override
  Future<Uri?> fallbackUri() async => null;
}

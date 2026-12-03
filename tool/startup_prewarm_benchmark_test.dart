// ignore_for_file: avoid_print
// Isolated gateway + disk benchmark; no decoder or production account.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:english_learning_player/core/audio/audio_engine.dart';
import 'package:english_learning_player/core/media_cache/cache_factory_native.dart';
import 'package:english_learning_player/core/media_cache/cache_policy.dart';
import 'package:english_learning_player/core/media_cache/media_cache_manager.dart';
import 'package:english_learning_player/core/media_cache/native_cache_backend.dart';
import 'package:english_learning_player/core/media_cache/native_cache_playback_gateway.dart';
import 'package:english_learning_player/core/media_cache/media_cache_playback_gateway.dart';
import 'package:english_learning_player/core/media_cache/native_range_reader.dart';
import 'package:english_learning_player/core/media_cache/range_fetcher.dart';
import 'package:english_learning_player/core/media_cache/remote_playback_descriptor.dart';

import 'startup_range_benchmark_test.dart' show summary;

void main() {
  test('controlled cold versus cache-init versus prefetch gateway startup', () async {
    const chunk = 256 * 1024, samples = 12;
    final bytes = Uint8List.fromList(List.generate(chunk * 8, (i) => i % 251));
    final root = await Directory.systemTemp.createTemp(
      'elp-prewarm-benchmark-',
    );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final origin = Uri(scheme: 'http', host: '127.0.0.1', port: server.port);
    final ports = <int>{};
    var requests = 0, transferred = 0;
    server.listen((req) async {
      final match = RegExp(r'^bytes=(\d+)-(\d+)$')
          .firstMatch(req.headers.value('range')!)!;
      final start = int.parse(match[1]!), end = int.parse(match[2]!) + 1;
      requests++;
      final newConnection = ports.add(req.connectionInfo!.remotePort);
      await Future<void>.delayed(
        Duration(milliseconds: 25 + (newConnection ? 35 : 0)),
      );
      final res = req.response;
      res.statusCode = 206;
      res.headers.contentType = ContentType('audio', 'mp4');
      res.headers.set(
        'content-range',
        'bytes $start-${end - 1}/${bytes.length}',
      );
      res.contentLength = end - start;
      res.add(Uint8List.sublistView(bytes, start, end));
      transferred += end - start;
      await res.close();
    });
    final data = <String, List<double>>{};
    void add(String key, num v) => (data[key] ??= []).add(v.toDouble());
    double ms(Stopwatch w) => w.elapsedMicroseconds / 1000;
    try {
      for (var i = 0; i < samples; i++) {
        final modes = ['cold', 'initialized', 'prefetched'];
        for (final mode in [...modes.skip(i % 3), ...modes.take(i % 3)]) {
          ports.clear();
          requests = 0;
          transferred = 0;
          final dir = Directory('${root.path}/$mode-$i');
          final manager = MediaCacheManager(
            NativeCacheBackend(dir),
            CachePolicy(maxBytes: 16 * 1024 * 1024),
          );
          final reader = NativeRangeReader(
            manager,
            NativeRangeFetcher.loopbackFixture(origin),
          );
          final cache = NativeMediaCache(manager, reader);
          final gateway = NativeCachePlaybackGateway(() async => cache);
          final d = RemotePlaybackDescriptor(
            profileId: 'fixture',
            cloudUid: 'fixture',
            materialId: 'fixture',
            sha256: sha256.convert(bytes).toString(),
            byteLength: bytes.length,
            mediaType: 'audio/mp4',
            storagePath: 'fixture',
            uri: Uri.https('fixture.invalid', 'audio'),
            expiresAt: DateTime.now().add(const Duration(hours: 1)),
          );
          final client = HttpClient();
          MediaSource? source;
          try {
            final pre = Stopwatch()..start();
            if (mode != 'cold') await gateway.initializeCache();
            if (mode == 'prefetched') {
              final token = PrewarmCancellation();
              expect(
                await gateway.prefetchFirstChunk(
                  d,
                  isCurrent: (_) async => true,
                  cancellation: token,
                  reserve: (n) => n <= chunk,
                ),
                chunk,
              );
              token.cancel();
            }
            add('${mode}_preparation_ms', ms(pre));
            final before = requests, beforeBytes = transferred;
            final watch = Stopwatch()..start();
            source = await gateway.open(
              d,
              isCurrent: (_) async => true,
              refresh: (_) async => d,
            );
            add('${mode}_gateway_open_ms', ms(watch));
            final uri = (source.rangeSource! as LoopbackByteSource).playbackUri;
            final req = await client.getUrl(uri);
            req.headers.set('range', 'bytes=0-${4 * chunk - 1}');
            final response = await req.close();
            expect(response.statusCode, 206);
            var count = 0;
            var first = false;
            await for (final part in response) {
              count += part.length;
              if (!first && count >= chunk) {
                first = true;
                add('${mode}_first_chunk_ms', ms(watch));
              }
            }
            expect(count, chunk * 4);
            add('${mode}_window_ms', ms(watch));
            add('${mode}_foreground_requests', requests - before);
            add('${mode}_foreground_bytes', transferred - beforeBytes);
            add('${mode}_total_requests', requests);
            add('${mode}_total_bytes', transferred);
            expect(requests, 4);
            expect(requests - before, mode == 'prefetched' ? 3 : 4);
          } finally {
            client.close(force: true);
            await source?.release?.call();
            await cache.close();
            if (await dir.exists()) await dir.delete(recursive: true);
          }
        }
      }
      print(
        'ELP_PREWARM_BENCH ${jsonEncode({'samples': samples, 'delayNewConnectionMs': 35, 'delayPerRequestMs': 25, 'chunkBytes': chunk, 'windowBytes': 4 * chunk, 'metrics': data.map((k, v) => MapEntry(k, summary(v)))})}',
      );
    } finally {
      await server.close(force: true);
      await root.delete(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 2)));
}

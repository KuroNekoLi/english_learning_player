// ignore_for_file: avoid_print
// Transport chunk tradeoff only, not a native decoder buffer benchmark.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:english_learning_player/core/media_cache/cache_policy.dart';
import 'package:english_learning_player/core/media_cache/media_cache_manager.dart';
import 'package:english_learning_player/core/media_cache/native_cache_backend.dart';
import 'package:english_learning_player/core/media_cache/native_range_reader.dart';
import 'package:english_learning_player/core/media_cache/range_fetcher.dart';
import 'package:english_learning_player/core/media_cache/remote_playback_descriptor.dart';

import 'startup_range_benchmark_test.dart' show summary;

void main() {
  test('chunk size startup versus throughput tradeoff', () async {
    const samples = 12, window = 1024 * 1024, first = 64 * 1024;
    final bytes = Uint8List.fromList(List.generate(window * 2, (i) => i % 251));
    final root = await Directory.systemTemp.createTemp('elp-buffer-bench-');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final endpoint = Uri(scheme: 'http', host: '127.0.0.1', port: server.port);
    final ports = <int>{};
    var requests = 0, sent = 0;
    server.listen((req) async {
      final match = RegExp(r'^bytes=(\d+)-(\d+)$')
          .firstMatch(req.headers.value('range')!)!;
      final start = int.parse(match[1]!), end = int.parse(match[2]!) + 1;
      final fresh = ports.add(req.connectionInfo!.remotePort);
      requests++;
      // Controlled transfer service time: 1 MiB/s plus per-request and per-socket costs.
      await Future<void>.delayed(
        Duration(
          milliseconds:
              25 + (fresh ? 35 : 0) + ((end - start) * 1000 / window).ceil(),
        ),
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
      sent += end - start;
      await res.close();
    });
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
    final data = <String, List<double>>{};
    void add(String key, num v) => (data[key] ??= []).add(v.toDouble());
    double ms(Stopwatch w) => w.elapsedMicroseconds / 1000;
    try {
      for (var i = 0; i < samples; i++) {
        const modes = [128, 256, 512];
        for (final kib in [...modes.skip(i % 3), ...modes.take(i % 3)]) {
          final chunk = kib * 1024;
          ports.clear();
          requests = 0;
          sent = 0;
          final dir = Directory('${root.path}/$i-$kib');
          final manager = MediaCacheManager(
            NativeCacheBackend(dir),
            CachePolicy(maxBytes: 16 * window, chunkBytes: chunk),
          );
          final reader = NativeRangeReader(
            manager,
            NativeRangeFetcher.loopbackFixture(endpoint),
          );
          try {
            final watch = Stopwatch()..start();
            final lease = (await manager.open(d, (_) async => true))!;
            var received = 0;
            await for (final part in reader.readRange(lease, 0, first)) {
              received += part.length;
            }
            expect(received, first);
            add('${kib}_first64k_ms', ms(watch));
            add('${kib}_first64k_origin_bytes', sent);
            expect(sent, chunk);
            await for (final part in reader.readRange(lease, first, window)) {
              received += part.length;
            }
            expect(received, window);
            expect(requests, window ~/ chunk);
            expect(sent, window);
            add('${kib}_window_ms', ms(watch));
            add('${kib}_window_requests', requests);
            await manager.release(lease);
          } finally {
            reader.close();
            await manager.close();
            if (await dir.exists()) await dir.delete(recursive: true);
          }
        }
      }
      print(
        'ELP_BUFFER_BENCH ${jsonEncode({'samples': samples, 'firstRequestedBytes': first, 'windowBytes': window, 'simulatedBytesPerSecond': window, 'perRequestDelayMs': 25, 'newSocketDelayMs': 35, 'metrics': data.map((k, v) => MapEntry(k, summary(v)))})}',
      );
    } finally {
      await server.close(force: true);
      await root.delete(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}

// ignore_for_file: avoid_print
// Isolated transport benchmark. No native decoder, credentials or user data.
// Run explicitly: flutter test --no-pub tool/startup_range_benchmark_test.dart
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

Map<String, Object> summary(List<double> values) {
  final sorted = [...values]..sort();
  final mid = sorted.length ~/ 2;
  return {
    'n': sorted.length,
    'median': sorted.length.isEven
        ? (sorted[mid - 1] + sorted[mid]) / 2
        : sorted[mid],
    'p95': sorted[(sorted.length * .95).ceil() - 1],
  };
}

void main() {
  test('local, warm and cold range transport benchmark', () async {
    const chunk = 256 * 1024;
    const samples = 12;
    final bytes = Uint8List.fromList(List.generate(chunk * 8, (i) => i % 251));
    final root = await Directory.systemTemp.createTemp(
      'elp-startup-benchmark-',
    );
    final file = await File('${root.path}/fixture.bin').writeAsBytes(bytes);
    final digest = sha256.convert(bytes).toString();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final endpoint = Uri(scheme: 'http', host: '127.0.0.1', port: server.port);
    final ports = <int>{};
    var requests = 0, sent = 0;
    var connectionDelay = Duration.zero;
    server.listen((req) async {
      final match = RegExp(r'^bytes=(\d+)-(\d+)$')
          .firstMatch(req.headers.value('range')!)!;
      final start = int.parse(match[1]!), end = int.parse(match[2]!) + 1;
      requests++;
      if (ports.add(req.connectionInfo!.remotePort)) {
        await Future<void>.delayed(connectionDelay);
      }
      final res = req.response;
      res.statusCode = 206;
      res.headers.set(
        'content-range',
        'bytes $start-${end - 1}/${bytes.length}',
      );
      res.headers.contentType = ContentType('audio', 'mp4');
      res.contentLength = end - start;
      res.add(Uint8List.sublistView(bytes, start, end));
      sent += end - start;
      await res.close();
    });
    final data = <String, List<double>>{};
    void add(String key, num value) => (data[key] ??= []).add(value.toDouble());
    double ms(Stopwatch watch) => watch.elapsedMicroseconds / 1000;
    try {
      for (final delay in [0, 35]) {
        connectionDelay = Duration(milliseconds: delay);
        for (var i = 0; i < samples; i++) {
          final clock = Stopwatch()..start();
          final local = await file.open();
          final first = await local.read(chunk);
          await local.close();
          expect(first.length, chunk);
          add('delay${delay}_local_first_ms', ms(clock));
          for (final reuse in i.isEven ? [false, true] : [true, false]) {
            final key = 'delay${delay}_${reuse ? 'pooled' : 'fresh'}';
            final dir = Directory('${root.path}/$key-$i');
            final manager = MediaCacheManager(
              NativeCacheBackend(dir),
              CachePolicy(maxBytes: 16 * 1024 * 1024),
            );
            final reader = NativeRangeReader(
              manager,
              NativeRangeFetcher.loopbackFixture(
                endpoint,
                reuseConnections: reuse,
              ),
            );
            final d = RemotePlaybackDescriptor(
              profileId: 'fixture',
              cloudUid: 'fixture',
              materialId: 'fixture',
              sha256: digest,
              byteLength: bytes.length,
              mediaType: 'audio/mp4',
              storagePath: 'fixture',
              uri: Uri.https('fixture.invalid', 'audio'),
              expiresAt: DateTime.now().add(const Duration(hours: 1)),
            );
            ports.clear();
            requests = 0;
            sent = 0;
            try {
              final timer = Stopwatch()..start();
              final lease = (await manager.open(d, (_) async => true))!;
              var count = 0;
              await for (final block in reader.readRange(lease, 0, chunk * 4)) {
                if (count == 0) add('${key}_cold_first_ms', ms(timer));
                count += block.length;
              }
              expect(count, chunk * 4);
              add('${key}_cold_window_ms', ms(timer));
              add('${key}_requests', requests);
              add('${key}_connections', ports.length);
              add('${key}_origin_bytes', sent);
              expect(requests, 4);
              expect(ports.length, reuse ? 1 : 4);
              await manager.release(lease);
              final warm = Stopwatch()..start();
              final cached = (await manager.open(d, (_) async => true))!;
              count = 0;
              await for (final block in reader.readRange(
                cached,
                0,
                chunk * 4,
              )) {
                if (count == 0) add('${key}_warm_first_ms', ms(warm));
                count += block.length;
              }
              expect(count, chunk * 4);
              expect(requests, 4);
              add('${key}_warm_window_ms', ms(warm));
              await manager.release(cached);
            } finally {
              reader.close();
              await manager.close();
              if (await dir.exists()) await dir.delete(recursive: true);
            }
          }
        }
      }
      print(
        'ELP_RANGE_BENCH ${jsonEncode({'samples': samples, 'chunkBytes': chunk, 'windowBytes': chunk * 4, 'metrics': data.map((k, v) => MapEntry(k, summary(v)))})}',
      );
    } finally {
      await server.close(force: true);
      await root.delete(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 2)));
}

// ignore_for_file: avoid_print
// Isolated actual AAC file and real local HTTP, no decoder or production data.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:english_learning_player/core/audio/audio_engine.dart';
import 'package:english_learning_player/core/media_cache/cache_factory_native.dart';
import 'package:english_learning_player/core/media_cache/cache_policy.dart';
import 'package:english_learning_player/core/media_cache/m4a_resume_index.dart';
import 'package:english_learning_player/core/media_cache/media_cache_manager.dart';
import 'package:english_learning_player/core/media_cache/native_cache_backend.dart';
import 'package:english_learning_player/core/media_cache/native_cache_playback_gateway.dart';
import 'package:english_learning_player/core/media_cache/media_cache_playback_gateway.dart';
import 'package:english_learning_player/core/media_cache/native_range_reader.dart';
import 'package:english_learning_player/core/media_cache/range_fetcher.dart';
import 'package:english_learning_player/core/media_cache/remote_playback_descriptor.dart';

import 'startup_range_benchmark_test.dart' show summary;
import 'm4a_resume_index_qa_test.dart' show run;

void main() {
  test('resume prefetch versus prefix-only with verified cached index', () async {
    const chunk = 256 * 1024, samples = 12, resume = 89000;
    final root = await Directory.systemTemp.createTemp('elp-resume-bench-');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    try {
      final file = File('${root.path}/fixture.m4a');
      await run('ffmpeg', [
        '-nostdin',
        '-v',
        'error',
        '-f',
        'lavfi',
        '-i',
        'anoisesrc=sample_rate=44100:amplitude=0.3:seed=12345',
        '-t',
        '120',
        '-c:a',
        'aac',
        '-q:a',
        '2',
        '-movflags',
        '+faststart',
        file.path,
      ]);
      final bytes = await file.readAsBytes();
      final prefix = Uint8List.sublistView(bytes, 0, chunk);
      final offset = m4aResumeByteOffset(prefix, bytes.length, resume)!;
      final start = offset ~/ chunk * chunk,
          end = (start + chunk).clamp(start, bytes.length);
      expect(start, greaterThan(chunk));
      final origin = Uri(scheme: 'http', host: '127.0.0.1', port: server.port);
      final ports = <int>{};
      var requests = 0, sent = 0;
      server.listen((req) async {
        final match = RegExp(r'^bytes=(\d+)-(\d+)$')
            .firstMatch(req.headers.value('range')!)!;
        final a = int.parse(match[1]!), b = int.parse(match[2]!) + 1;
        final fresh = ports.add(req.connectionInfo!.remotePort);
        requests++;
        await Future<void>.delayed(
          Duration(milliseconds: 25 + (fresh ? 35 : 0)),
        );
        final res = req.response;
        res.statusCode = 206;
        res.headers.contentType = ContentType('audio', 'mp4');
        res.headers.set('content-range', 'bytes $a-${b - 1}/${bytes.length}');
        res.contentLength = b - a;
        res.add(Uint8List.sublistView(bytes, a, b));
        sent += b - a;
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
      final metrics = <String, List<double>>{};
      void add(String key, num value) =>
          (metrics[key] ??= []).add(value.toDouble());
      double ms(Stopwatch w) => w.elapsedMicroseconds / 1000;
      for (var i = 0; i < samples; i++) {
        for (final optimized in i.isEven ? [false, true] : [true, false]) {
          final label = optimized ? 'resume' : 'prefix';
          final dir = Directory('${root.path}/$i-$label');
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
          final client = HttpClient();
          MediaSource? source;
          try {
            final lease = (await manager.open(d, (_) async => true))!;
            await manager.writeChunk(lease, 0, prefix);
            await manager.release(lease);
            ports.clear();
            requests = 0;
            sent = 0;
            final pre = Stopwatch()..start();
            final token = PrewarmCancellation();
            expect(
              await gateway.prefetchFirstChunk(
                d,
                isCurrent: (_) async => true,
                cancellation: token,
                reserve: (n) => n <= chunk,
                resumePositionMs: optimized ? resume : null,
              ),
              optimized ? end - start : 0,
            );
            token.cancel();
            add('${label}_prewarm_ms', ms(pre));
            final before = requests;
            final watch = Stopwatch()..start();
            source = await gateway.open(
              d,
              isCurrent: (_) async => true,
              refresh: (_) async => d,
            );
            final req = await client.getUrl(
              (source.rangeSource! as LoopbackByteSource).playbackUri,
            );
            req.headers.set('range', 'bytes=$start-${end - 1}');
            final response = await req.close();
            expect(response.statusCode, 206);
            final output = await response.fold<BytesBuilder>(
              BytesBuilder(copy: false),
              (b, v) => b..add(v),
            );
            expect(
              output.takeBytes(),
              Uint8List.sublistView(bytes, start, end),
            );
            add('${label}_open_to_resume_chunk_ms', ms(watch));
            add('${label}_foreground_requests', requests - before);
            add('${label}_total_requests', requests);
            add('${label}_total_origin_bytes', sent);
            expect(requests, 1);
            expect(requests - before, optimized ? 0 : 1);
          } finally {
            client.close(force: true);
            await source?.release?.call();
            await cache.close();
            if (await dir.exists()) await dir.delete(recursive: true);
          }
        }
      }
      print(
        'ELP_RESUME_BENCH ${jsonEncode({'samples': samples, 'resumeMs': resume, 'sampleOffset': offset, 'chunkStart': start, 'chunkBytes': end - start, 'prefixAlreadyCached': true, 'perRequestMs': 25, 'newConnectionMs': 35, 'metrics': metrics.map((k, v) => MapEntry(k, summary(v)))})}',
      );
    } finally {
      await server.close(force: true);
      await root.delete(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 2)));
}

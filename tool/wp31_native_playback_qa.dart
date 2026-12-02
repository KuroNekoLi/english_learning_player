import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:audio_service/audio_service.dart' as service;
import 'package:english_learning_player/core/audio/english_audio_handler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:just_audio/just_audio.dart' as ja;
import 'package:path_provider/path_provider.dart';

import 'package:english_learning_player/core/audio/audio_engine.dart';
import 'package:english_learning_player/core/audio/just_audio_adapter.dart';
import 'package:english_learning_player/core/audio/just_audio_player_port.dart';
import 'package:english_learning_player/core/media_cache/cache_factory_native.dart';
import 'package:english_learning_player/core/media_cache/cache_policy.dart';
import 'package:english_learning_player/core/media_cache/media_cache_manager.dart';
import 'package:english_learning_player/core/media_cache/native_cache_backend.dart';
import 'package:english_learning_player/core/media_cache/native_cached_playback.dart';
import 'package:english_learning_player/core/media_cache/loopback_media_gateway.dart';
import 'package:english_learning_player/core/media_cache/adaptive_prefetch_budget.dart';
import 'package:english_learning_player/core/media_cache/native_range_reader.dart';
import 'package:english_learning_player/core/media_cache/range_fetcher.dart';
import 'package:english_learning_player/core/media_cache/remote_playback_descriptor.dart';

/// QA-only entrypoint. Never use a real account, URL or production cache.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    const MaterialApp(
      home: Scaffold(body: Center(child: Text('WP-31.4 Native playback QA'))),
    ),
  );
  final base = await getApplicationCacheDirectory();
  final fixture = File('${base.path}/wp31-qa-fixture.m4a');
  final log = File('${base.path}/wp31-qa-result.jsonl');
  await log.writeAsString('');
  void record(String phase, Map<String, Object?> values) {
    final row = jsonEncode({
      'phase': phase,
      'time': DateTime.now().toIso8601String(),
      ...values,
    });
    log.writeAsStringSync('$row\n', mode: FileMode.append, flush: true);
    // ignore: avoid_print
    print('WP31QA $row');
  }

  final observer = _Lifecycle(
    (state) => record('lifecycle', {'state': state.name}),
  );
  WidgetsBinding.instance.addObserver(observer);
  HttpServer? server;
  NativeMediaCache? cache;
  JustAudioAdapter? engine;
  EnglishAudioHandler? handler;
  try {
    final length = await fixture.length();
    final hash = (await sha256.bind(fixture.openRead()).first).toString();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final uri = Uri.parse('http://127.0.0.1:${server.port}/fixture.m4a');
    var requestCount = 0;
    var servedBytes = 0;
    server.listen((req) async {
      final match = RegExp(r'^bytes=(\d+)-(\d*)$')
          .firstMatch(req.headers.value('range') ?? '');
      final first = match == null ? 0 : int.parse(match[1]!);
      final last = match == null || match[2]!.isEmpty
          ? length
          : (int.parse(match[2]!) + 1).clamp(0, length);
      final res = req.response;
      if (first >= last || first < 0) {
        res.statusCode = 416;
        await res.close();
        return;
      }
      requestCount++;
      res.statusCode = match == null ? 200 : 206;
      res.headers.contentType = ContentType('audio', 'mp4');
      res.headers.set('accept-ranges', 'bytes');
      if (match != null) {
        res.headers.set('content-range', 'bytes $first-${last - 1}/$length');
      }
      res.contentLength = last - first;
      try {
        await for (final part in fixture.openRead(first, last)) {
          res.add(part);
          await res.flush();
          servedBytes += part.length;
        }
        await res.close();
      } on Exception {
        // Closing the player's request is expected during a seek or stop.
      }
    });
    const backgroundOnly = bool.fromEnvironment('ELP_QA_BACKGROUND_ONLY');
    final root = await Directory(
      '${base.path}/wp31-gateway-v4-qa-cache${backgroundOnly ? '-background-${DateTime.now().millisecondsSinceEpoch}' : ''}',
    ).create(recursive: true);
    final manager = MediaCacheManager(
      NativeCacheBackend(root),
      CachePolicy(maxBytes: CachePolicy.mib * 64),
    );
    final reader = NativeRangeReader(
      manager,
      NativeRangeFetcher.loopbackFixture(uri),
    );
    cache = NativeMediaCache(manager, reader);
    final player = ja.AudioPlayer(
      handleInterruptions: false,
      audioLoadConfiguration: const ja.AudioLoadConfiguration(
        androidLoadControl: ja.AndroidLoadControl(
          backBufferDuration: Duration(seconds: 30),
        ),
      ),
    );
    await player.setVolume(0);
    engine = JustAudioAdapter(player: JustAudioPlayerPort(player: player));
    final candidate = EnglishAudioHandler(engine);
    try {
      handler = await service.AudioService.init<EnglishAudioHandler>(
        builder: () => candidate,
        config: const service.AudioServiceConfig(
          androidNotificationChannelId: 'com.linli.englishlearningplayer.audio',
          androidNotificationChannelName: 'English Learning Player',
          androidStopForegroundOnPause: false,
        ),
      );
      record('media_session', {'initialized': true});
    } catch (e) {
      await candidate.close();
      record('media_session', {
        'initialized': false,
        'type': e.runtimeType.toString(),
      });
    }
    final descriptor = RemotePlaybackDescriptor(
      profileId: 'qa-profile',
      cloudUid: 'qa-owner',
      materialId: 'qa-fixture',
      sha256: hash,
      byteLength: length,
      mediaType: 'audio/mp4',
      storagePath: 'qa',
      uri: Uri.parse('https://storage.googleapis.com/qa/fixture'),
      expiresAt: DateTime.now().add(const Duration(hours: 1)),
    );
    final sharedBudget = AdaptivePrefetchBudget();
    Future<MediaSource> cachedSource() async {
      final lease = (await manager.open(descriptor, (_) async => true))!;
      final source = NativeCachedPlayback(
        cache!,
        lease,
        isCurrent: (_) async => true,
        refresh: (_) async => descriptor,
        onUnsupported: () {},
      );
      final gateway = await LoopbackMediaGateway.start(
        source,
        chunkBytes: manager.chunkBytes,
        budget: sharedBudget,
        diagnostic: (event) => record('gateway', event),
      );
      return MediaSource(
        materialId: 'qa-fixture',
        uri: descriptor.uri,
        rangeSource: gateway,
        release: () async {
          await gateway.close();
          await source.close();
        },
      );
    }

    void snapshot(String phase, [Map<String, Object?> extra = const {}]) {
      final state = engine!.snapshot;
      record(phase, {
        'positionMs': state.positionMs,
        'durationMs': state.durationMs,
        'bufferedMs': state.bufferedMs,
        'state': state.processingState.name,
        'playing': state.playing,
        'budgetBytes': sharedBudget.availableBytes.round(),
        'originRequests': reader.originRequests,
        'originBytes': reader.originBytes,
        'hitBytes': reader.hitBytes,
        'serverRequests': requestCount,
        'serverServedBytes': servedBytes,
        ...extra,
      });
    }

    Future<void> load(MediaSource source, String phase) async {
      final watch = Stopwatch()..start();
      await engine!.load(source).timeout(const Duration(seconds: 25));
      snapshot(phase, {'loadMs': watch.elapsedMilliseconds});
      await handler?.publishMediaItem(
        id: source.materialId,
        title: 'WP-31.4 synthetic audio',
        durationMs: engine!.snapshot.durationMs,
      );
    }

    Future<void> observe(String phase, int seconds) async {
      await engine!.play();
      for (var i = 0; i < seconds; i++) {
        await Future<void>.delayed(const Duration(seconds: 1));
        if (phase == 'ab_loop' || i == seconds - 1 || (i + 1) % 5 == 0) {
          snapshot(phase);
        }
      }
      await engine!.pause();
    }

    record('start', {'platform': Platform.operatingSystem, 'length': length});
    if (backgroundOnly) {
      await load(await cachedSource(), 'background_loaded');
      snapshot('background_start');
      await observe('background_play', 60);
      await engine.unload();
      snapshot('done', {'cacheBytes': (await manager.stats()).bytes});
      return;
    }
    await load(MediaSource(materialId: 'qa-direct', uri: uri), 'direct_loaded');
    await observe('direct_play', 8);
    try {
      await engine.setSentenceLoop(TimeRange(3000, 6000));
      await observe('direct_ab_loop', 8);
      await engine.setSentenceLoop(null);
    } catch (e) {
      record('direct_ab_error', {
        'type': e.runtimeType.toString(),
        'failure': e is AudioEngineException ? e.failure.name : null,
      });
    }
    await engine.unload();
    snapshot('direct_unloaded');
    await load(await cachedSource(), 'cold_loaded');
    await observe('cold_play', 12);
    await engine.seekTo(const Duration(seconds: 3));
    await observe('back_seek', 4);
    await engine.unload();
    snapshot('cold_unloaded');
    await load(await cachedSource(), 'warm_loaded');
    await observe('warm_play', 8);
    await engine.seekTo(const Duration(minutes: 15));
    await observe('far_seek', 5);
    try {
      await engine.setSentenceLoop(TimeRange(900000, 903000));
      await observe('ab_loop', 24);
      await engine.setSentenceLoop(null).timeout(const Duration(seconds: 30));
      await observe('after_clear_clip', 5);
    } catch (e) {
      record('ab_error', {
        'type': e.runtimeType.toString(),
        'failure': e is AudioEngineException ? e.failure.name : null,
      });
    }
    // Background QA runs independently: a failed clip must not contaminate it.
    await engine.unload();
    snapshot('done', {'cacheBytes': (await manager.stats()).bytes});
  } catch (e) {
    record('error', {'type': e.runtimeType.toString()});
  } finally {
    WidgetsBinding.instance.removeObserver(observer);
    await handler?.close();
    await engine?.dispose();
    await cache?.close();
    await server?.close(force: true);
    if (Platform.isMacOS) exit(0);
  }
}

final class _Lifecycle with WidgetsBindingObserver {
  _Lifecycle(this.callback);
  final void Function(AppLifecycleState) callback;
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => callback(state);
}

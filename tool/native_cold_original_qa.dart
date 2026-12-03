// Isolated visual QA entrypoint. No production Firebase or media writes.
import 'dart:convert';
import 'dart:async';
import 'dart:io';

import 'package:english_learning_player/core/media_cache/remote_playback_descriptor.dart';
import 'package:english_learning_player/core/media_cache/range_fetcher.dart';
import 'package:english_learning_player/core/media_cache/native_range_reader.dart';
import 'package:english_learning_player/core/media_cache/loopback_media_gateway.dart';
import 'package:english_learning_player/core/media_cache/native_cached_playback.dart';
import 'package:english_learning_player/core/media_cache/native_cache_backend.dart';
import 'package:english_learning_player/core/media_cache/media_cache_manager.dart';
import 'package:english_learning_player/core/media_cache/cache_policy.dart';
import 'package:english_learning_player/core/media_cache/cache_factory_native.dart';

import 'package:english_learning_player/features/learning_content/learning_content_dependencies.dart';

import 'package:flutter/gestures.dart';
import 'package:english_learning_player/core/audio/just_audio_adapter.dart';
import 'package:english_learning_player/features/subtitles/domain/srt_parser.dart';
import 'package:english_learning_player/features/subtitles/domain/bilingual_subtitle_splitter.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:english_learning_player/core/design_system/editorial_theme.dart';
import 'package:english_learning_player/core/db/account_scope.dart';
import 'package:english_learning_player/core/db/account_database_providers.dart';
import 'package:english_learning_player/core/audio/audio_engine.dart';
import 'package:english_learning_player/core/audio/audio_engine_provider.dart';
import 'package:english_learning_player/core/audio/audio_media_session_provider.dart';
import 'package:english_learning_player/core/audio/speech_playback.dart';
import 'package:english_learning_player/features/bookmarks/bookmark_dependencies.dart';
import 'package:english_learning_player/features/progress/progress_dependencies.dart';
import 'package:english_learning_player/features/progress/domain/progress_models.dart';
import 'package:english_learning_player/features/library/material_repository.dart';
import 'package:english_learning_player/features/library/library_dependencies.dart';
import 'package:english_learning_player/features/subtitles/domain/subtitle_models.dart';
import 'package:english_learning_player/features/subtitles/domain/subtitle_timeline.dart';
import 'package:english_learning_player/features/player/player_dependencies.dart';
import 'package:english_learning_player/features/player/player_page.dart';
import 'package:english_learning_player/features/player/widgets/playback_controls.dart';
import 'package:english_learning_player/features/player/widgets/subtitle_cue_card.dart';
import 'package:english_learning_player/features/player/services/material_playback_loader.dart';
import 'package:english_learning_player/features/dictionary/dictionary_dependencies.dart';
import 'package:english_learning_player/features/dictionary/data/dictionary_repository.dart';
import 'package:english_learning_player/features/dictionary/domain/word.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_document.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_source.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_playback_index.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_notes.dart';
import 'package:english_learning_player/features/learning_content/domain/personal_learning.dart';
import 'package:english_learning_player/features/learning_content/personal_learning_view_model.dart';
import 'package:english_learning_player/features/learning_content/learning_content_repository.dart';
import 'package:english_learning_player/features/learning_content/learning_playback_dependencies.dart';
import 'package:english_learning_player/features/learning_content/learning_notes_view_model.dart';

import '../test/fakes/fake_audio_media_session.dart';
import '../test/fakes/fake_bookmark_repository.dart';
import '../test/fakes/fake_progress_repository.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final uri = Uri.parse('http://127.0.0.1:8772/sample.m4a');
  Future<List<int>> fetch(String path) async {
    final client = HttpClient();
    try {
      final response = await (await client.getUrl(uri.resolve(path))).close();
      if (response.statusCode != 200)
        throw StateError('HTTP ${response.statusCode}');
      return await response.expand((chunk) => chunk).toList();
    } finally {
      client.close();
    }
  }

  final meta =
      jsonDecode(utf8.decode(await fetch('meta.json'))) as Map<String, dynamic>;
  final word = meta['word'] as String;
  final start = meta['start'] as int;
  final end = meta['end'] as int;
  final root = await Directory.systemTemp.createTemp('elp-cold-preview-');
  final manager = MediaCacheManager(
    NativeCacheBackend(root),
    CachePolicy(maxBytes: 64 * 1024 * 1024),
  );
  final reader = NativeRangeReader(
    manager,
    NativeRangeFetcher.loopbackFixture(uri),
  );
  final cache = NativeMediaCache(manager, reader);
  final descriptor = RemotePlaybackDescriptor(
    profileId: 'qa',
    cloudUid: 'qa',
    materialId: 'material-1',
    sha256: meta['sha256'],
    byteLength: meta['bytes'],
    mediaType: 'audio/mp4',
    storagePath: 'qa',
    uri: Uri.parse('https://storage.googleapis.com/qa/fixture'),
    expiresAt: DateTime.now().add(const Duration(hours: 1)),
  );
  final lease = (await manager.open(descriptor, (_) async => true))!;
  final cached = NativeCachedPlayback(
    cache,
    lease,
    isCurrent: (_) async => true,
    refresh: (_) async => descriptor,
    onUnsupported: () {},
  );
  final gateway = await LoopbackMediaGateway.start(
    cached,
    chunkBytes: manager.chunkBytes,
    diagnostic: (event) =>
        print('NATIVE_UI_QA ${jsonEncode({'event': 'gateway', ...event})}'),
  );
  print(
    'NATIVE_UI_QA ${jsonEncode({'event': 'cold_start', 'cacheBytes': (await manager.stats()).bytes, 'originBytes': reader.originBytes, 'word': word, 'start': start, 'end': end, 'mediaBytes': descriptor.byteLength})}',
  );
  final raw = await fetch('sample.srt');
  final payload =
      jsonDecode(utf8.decode(await fetch('sample.json'))) as LearningJson;
  final material = LearningMaterial(
    id: 'material-1',
    ownerId: 'owner-1',
    title: 'BBC — native original audio QA',
    audioAssetId: 'asset-1',
    status: MaterialStatus.localReady,
    createdAt: DateTime.utc(2026),
    durationMs: 330327,
  );
  final pair = const BilingualSubtitleSplitter().split(
    const SrtParser().parse(raw).cues,
  )!;
  final tracks = [
    for (final (lang, cues) in [('en', pair.english), ('zh-TW', pair.chinese)])
      SubtitleTrack(
        id: lang,
        ownerId: material.ownerId,
        materialId: material.id,
        languageTag: lang,
        sourceName: 'sample.srt',
        originalBytes: raw,
        revision: 1,
        offsetMs: 0,
        selectionMode: SubtitleSelectionMode.manual,
        isSelected: true,
        cues: cues,
      ),
  ];
  final source = LearningSource.fromTracks(tracks[0], chinese: tracks[1]);
  final validated = const LearningContentValidator().validate(
    utf8.encode(jsonEncode(payload)),
    source,
  );
  final snapshot = LearningContentSnapshot(
    revision: LearningRevision(
      materialId: material.id,
      documentId: 'fixture',
      generationKey: validated.generationKey,
      importedAtMs: 0,
      isSelected: true,
    ),
    availability: LearningAvailability.current,
    payload: validated.json,
    validated: validated,
    englishTrackId: tracks[0].id,
    englishTrackRevision: 1,
    englishOffsetMs: 0,
    timeline: SubtitleTimeline(tracks[0], tracks[1]),
  );
  final index = LearningPlaybackIndex.build(snapshot, tracks[0], tracks[1])!;
  final allNotes = projectLearningNotes(
    snapshot: snapshot,
    materialTitle: material.title,
    history: const [],
    pendingCount: 0,
  );
  final notes = LearningNotesState(
    availability: allNotes.availability,
    documentId: allNotes.documentId,
    notes: allNotes.notes
        .where((n) => n.displayText.toLowerCase() == word)
        .toList(),
  );
  if (notes.notes.length != 1) throw StateError('target not unique');
  final audio = JustAudioAdapter();
  final progress = FakeProgressRepository();
  progress.localPositions[material.id] = LocalPlaybackPosition(
    materialId: material.id,
    positionMs: 0,
    lastPlayedAtMs: 1,
  );
  runApp(
    ProviderScope(
      overrides: [
        accountScopeProvider.overrideWithValue(AccountScope(material.ownerId)),
        audioEngineProvider.overrideWithValue(audio),
        audioMediaSessionProvider.overrideWith(
          (ref) async => FakeAudioMediaSession(),
        ),
        progressRepositoryProvider.overrideWith((ref) async => progress),
        bookmarkRepositoryProvider.overrideWith(
          (ref) async => FakeBookmarkRepository(),
        ),
        materialRepositoryProvider.overrideWith(
          (ref) async => _FakeMaterialRepository(material, tracks),
        ),
        materialPlaybackLoaderProvider.overrideWith(
          (ref) async => _FixedLoader(
            MaterialPlaybackBundle(
              material: material,
              source: MediaSource(
                materialId: material.id,
                uri: descriptor.uri,
                rangeSource: gateway,
                release: () async {
                  await gateway.close();
                  await cached.close();
                  await cache.close();
                },
              ),
              subtitleTracks: tracks,
            ),
          ),
        ),
        savedDictionaryWordsProvider.overrideWith((ref) async => []),
        dictionaryRepositoryProvider.overrideWith(
          (ref) async => _FixtureDictionaryRepository(),
        ),
        speechPlaybackProvider.overrideWithValue(
          SpeechPlayback(audio, _FixtureSpeech()),
        ),
        learningContentRepositoryProvider.overrideWith(
          (ref) async => _NativeFixtureRepository(material.ownerId, snapshot),
        ),
        learningPlaybackIndexProvider.overrideWith((ref, key) async => index),
        learningNotesProvider.overrideWith((ref, key) async => notes),
        personalLearningProvider.overrideWith(
          (ref, key) async => const PersonalLearningSnapshot(),
        ),
      ],
      child: _Measure(
        audio: audio,
        word: word,
        start: start,
        end: end,
        reader: reader,
        manager: manager,
        child: MaterialApp(
          theme: EditorialTheme.light,
          darkTheme: EditorialTheme.dark,
          themeMode: Uri.base.queryParameters['theme'] == 'dark'
              ? ThemeMode.dark
              : ThemeMode.light,
          home: PlayerPage(material: material),
        ),
      ),
    ),
  );
}

class _Measure extends StatefulWidget {
  const _Measure({
    required this.child,
    required this.audio,
    required this.word,
    required this.start,
    required this.end,
    required this.reader,
    required this.manager,
  });
  final String word;
  final int start, end;
  final NativeRangeReader reader;
  final MediaCacheManager manager;
  final Widget child;
  final AudioEngine audio;
  @override
  State<_Measure> createState() => _MeasureState();
}

class _MeasureState extends State<_Measure> {
  int pointer = 0;
  bool started = false;
  void log(String event, Map<String, Object?> data) =>
      print('NATIVE_UI_QA ${jsonEncode({'event': event, ...data})}');
  List<Element> find(bool Function(Widget) predicate) {
    final result = <Element>[];
    void visit(Element e) {
      if (e.widget is Offstage && (e.widget as Offstage).offstage) return;
      if (predicate(e.widget)) result.add(e);
      e.visitChildren(visit);
    }

    (context as Element).visitChildren(visit);
    return result;
  }

  Future<Element> waitFor(bool Function(Widget) predicate) async {
    for (var i = 0; i < 100; i++) {
      final matches = find(predicate);
      if (matches.isNotEmpty) return matches.first;
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    throw StateError('Widget not found');
  }

  Future<void> tap(Element e) async {
    await Scrollable.ensureVisible(e, alignment: .2);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final box = e.findRenderObject() as RenderBox;
    final pos = box.localToGlobal(box.size.center(Offset.zero));
    final id = ++pointer;
    GestureBinding.instance.handlePointerEvent(
      PointerDownEvent(pointer: id, position: pos),
    );
    GestureBinding.instance.handlePointerEvent(
      PointerUpEvent(pointer: id, position: pos),
    );
    await Future<void>.delayed(const Duration(milliseconds: 300));
  }

  Future<void> run() async {
    try {
      await Future<void>.delayed(const Duration(seconds: 2));
      await tap(
        await waitFor((w) => w.key == const ValueKey('workspace-tab-1')),
      );
      await tap(await waitFor((w) => w is Text && w.data == widget.word));
      log('opened_word', {});
      for (var i = 0; i < 2; i++) {
        final original = await waitFor(
          (w) => w is Tooltip && w.message == '播放字幕原音（整句）',
        );
        final previous = widget.audio.snapshot.positionMs;
        final originBefore = widget.reader.originBytes;
        final hitsBefore = widget.reader.hitBytes;
        log('before_clip', {
          'run': i,
          'position': previous,
          'buffered': widget.audio.snapshot.bufferedMs,
          'originBytes': originBefore,
          'hitBytes': hitsBefore,
          'cacheBytes': (await widget.manager.stats()).bytes,
        });
        final clock = Stopwatch()..start();
        var max = 0;
        var min = 999999999;
        var count = 0;
        final sub = widget.audio.snapshots.listen((s) {
          log('snapshot', {
            'run': i,
            'ms': clock.elapsedMilliseconds,
            'position': s.positionMs,
            'playing': s.playing,
            'state': s.processingState.name,
            'buffered': s.bufferedMs,
          });
          if (s.playing) {
            count++;
            if (s.positionMs < min) min = s.positionMs;
            if (s.positionMs > max) max = s.positionMs;
          }
        });
        await tap(original);
        log('tapped_original', {'run': i});
        for (var n = 0; n < 125; n++) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          if (count > 0 &&
              !widget.audio.snapshot.playing &&
              (widget.audio.snapshot.positionMs - previous).abs() < 500)
            break;
        }
        await sub.cancel();
        log('result', {
          'run': i,
          'elapsed': clock.elapsedMilliseconds,
          'min': min,
          'max': max,
          'count': count,
          'restored': widget.audio.snapshot.positionMs,
          'previous': previous,
          'originDelta': widget.reader.originBytes - originBefore,
          'hitDelta': widget.reader.hitBytes - hitsBefore,
          'pass':
              min >= widget.start - 440 &&
              min <= widget.start + 1060 &&
              max >= widget.end - 120 &&
              max < widget.end + 1380,
        });
      }
      log('done', {});
    } catch (e, st) {
      log('error', {'message': e.toString(), 'stack': st.toString()});
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!started) {
      started = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(run()));
    }
    return widget.child;
  }
}

final class _FixedLoader implements MaterialPlaybackLoader {
  const _FixedLoader(this.bundle);

  final MaterialPlaybackBundle bundle;

  @override
  Future<MaterialPlaybackBundle> load(LearningMaterial material) async =>
      bundle;
}

final class _FixtureDictionaryRepository implements DictionaryRepository {
  @override
  Future<Word> lookupWord(String word) async => Word(
    word: word,
    pronunciations: const WordPronunciations(uk: '', us: ''),
    entries: const [],
  );
}

final class _FakeMaterialRepository implements MaterialRepository {
  const _FakeMaterialRepository(this.material, this.tracks);

  final LearningMaterial material;
  final List<SubtitleTrack> tracks;

  @override
  Future<StoredAudioAsset?> audioAssetForMaterial(String materialId) async =>
      null;

  @override
  Future<InsertMaterialResult> insertAudio({
    required StoredAudioAsset asset,
    required String sourceKey,
    required String title,
    required String materialId,
    required DateTime createdAt,
  }) => throw UnsupportedError('Not needed in bookmark playback test.');

  @override
  Future<List<LearningMaterial>> listMaterials() async => [material];

  @override
  Future<void> saveDuration({
    required String materialId,
    required int durationMs,
  }) async {}

  @override
  Future<List<SubtitleTrack>> listSubtitleTracks(String materialId) async =>
      tracks;

  @override
  Future<SubtitleTrack> saveSubtitleTrack(
    SubtitleTrack track, {
    required bool manual,
  }) => throw UnsupportedError('Not needed in bookmark playback test.');
}

class _FixtureSpeech implements SpeechPort {
  @override
  Future<void> speak(String text, String locale) async {}
  @override
  Future<void> stop() async {}
}

final class _NativeFixtureRepository implements LearningContentRepository {
  _NativeFixtureRepository(this.ownerId, this.snapshot);
  @override
  final String ownerId;
  final LearningContentSnapshot snapshot;
  @override
  Future<LearningContentSnapshot?> current(String materialId) async =>
      snapshot.revision.materialId == materialId ? snapshot : null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

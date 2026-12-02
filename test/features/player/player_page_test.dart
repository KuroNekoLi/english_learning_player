import 'dart:async';

import 'package:english_learning_player/features/player/widgets/subtitle_cue_card.dart';
import 'package:english_learning_player/features/learning_content/domain/personal_learning.dart';
import 'package:english_learning_player/features/learning_content/personal_learning_view_model.dart';
import 'package:flutter/services.dart';
import 'package:drift/native.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/core/audio/speech_playback.dart';
import 'package:english_learning_player/features/learning/domain/learning_session.dart';
import 'package:english_learning_player/features/learning_content/data/sqlite_learning_content_repository.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_playback_index.dart';
import 'package:english_learning_player/features/library/data/sqlite_subtitle_track_store.dart';
import 'package:english_learning_player/features/player/player_view_model.dart';

import '../learning_content/learning_repository_test.dart' show seed, original;

import 'package:english_learning_player/core/db/account_scope.dart';
import 'package:english_learning_player/core/db/account_database_providers.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_notes.dart';
import 'package:english_learning_player/features/learning_content/learning_notes_view_model.dart';
import 'package:english_learning_player/features/learning_content/learning_playback_dependencies.dart';
import 'package:english_learning_player/core/design_system/editorial_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:english_learning_player/features/player/subtitle_style.dart';
import 'package:english_learning_player/features/dictionary/domain/saved_dictionary_word.dart';
import 'package:english_learning_player/core/audio/audio_engine_provider.dart';
import 'package:english_learning_player/core/audio/audio_engine.dart';
import 'package:english_learning_player/core/audio/audio_media_session_provider.dart';
import 'package:english_learning_player/core/sync/progress_policy.dart';
import 'package:english_learning_player/features/progress/domain/progress_models.dart';
import 'package:english_learning_player/features/library/material_repository.dart';
import 'package:english_learning_player/features/player/player_dependencies.dart';
import 'package:english_learning_player/features/player/player_page.dart';
import 'package:english_learning_player/features/player/services/material_playback_loader.dart';
import 'package:english_learning_player/features/bookmarks/bookmark_dependencies.dart';
import 'package:english_learning_player/features/subtitles/domain/subtitle_models.dart';
import 'package:english_learning_player/features/bookmarks/bookmarks_page.dart';
import 'package:english_learning_player/features/bookmarks/domain/bookmark.dart';
import 'package:english_learning_player/features/library/library_dependencies.dart';
import 'package:english_learning_player/features/dictionary/data/dictionary_repository.dart';
import 'package:english_learning_player/features/dictionary/dictionary_dependencies.dart';
import 'package:english_learning_player/features/dictionary/domain/word.dart';
import 'package:english_learning_player/features/dictionary/domain/original_word_context.dart';
import 'package:english_learning_player/features/progress/progress_dependencies.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/rendering.dart';

import '../../fakes/fake_audio_engine.dart';
import '../../fakes/fake_audio_media_session.dart';
import '../../fakes/fake_bookmark_repository.dart';
import '../../fakes/fake_progress_repository.dart';

void main() {
  late LearningMaterial material;
  late Uri mediaUri;
  late List<SubtitleTrack> tracks;
  late FakeAudioEngine audio;
  late FakeBookmarkRepository bookmarks;
  late FakeProgressRepository progress;
  late FakeAudioMediaSession mediaSession;
  OriginalWordContext? savedOriginalContext;
  late List<SavedDictionaryWord> savedWords;
  late Widget Function({TextScaler textScaler, ThemeMode themeMode}) buildApp;
  var enableLearningNotes = false;
  LearningPlaybackIndex? learningIndex;
  Completer<LearningPlaybackIndex?>? pendingIndexRefresh;
  LearningNotesState learningNotes = const LearningNotesState();
  int indexLoads = 0;
  int clipRequests = 0;

  setUp(() {
    enableLearningNotes = false;
    learningIndex = null;
    pendingIndexRefresh = null;
    learningNotes = const LearningNotesState();
    indexLoads = 0;
    clipRequests = 0;
    material = LearningMaterial(
      id: 'material-1',
      ownerId: 'owner-1',
      title: 'A lesson',
      audioAssetId: 'asset-1',
      status: MaterialStatus.localReady,
      createdAt: DateTime.utc(2026),
      durationMs: 60_000,
    );
    mediaUri = Uri.parse('file:///tmp/lesson.m4a');
    tracks = [
      _track(
        id: 'en-track',
        language: 'en',
        selected: true,
        cues: const [
          SubtitleCue(
            id: 'en-1',
            sequence: 9,
            startMs: 1000,
            endMs: 2500,
            text: 'A sentence to learn.',
          ),
        ],
      ),
      _track(
        id: 'zh-track',
        language: 'zh-TW',
        selected: true,
        cues: const [
          SubtitleCue(
            id: 'zh-1',
            sequence: 1,
            startMs: 1000,
            endMs: 2500,
            text: '一句練習句。',
          ),
        ],
      ),
    ];
    audio = FakeAudioEngine({mediaUri: 60_000});
    bookmarks = FakeBookmarkRepository();
    progress = FakeProgressRepository();
    mediaSession = FakeAudioMediaSession();
    savedOriginalContext = null;
    savedWords = [];
    SharedPreferences.setMockInitialValues({});
    buildApp =
        ({
          TextScaler textScaler = TextScaler.noScaling,
          ThemeMode themeMode = ThemeMode.light,
        }) => ProviderScope(
          overrides: [
            if (enableLearningNotes) ...[
              accountScopeProvider.overrideWithValue(AccountScope('owner-1')),
              learningPlaybackIndexProvider.overrideWith((ref, key) async {
                indexLoads++;
                if (indexLoads > 1 && pendingIndexRefresh != null) {
                  return pendingIndexRefresh!.future;
                }
                return learningIndex;
              }),
              learningClipRangeProvider.overrideWithValue((
                request,
                documentId,
                itemId,
                index,
                duration,
              ) async {
                clipRequests++;
                if (documentId != learningNotes.documentId) return null;
                final note = learningNotes.notes.singleWhere(
                  (n) => n.id == itemId,
                );
                final context = note.contexts[index].originalContext!;
                return TimeRange(context.startMs, context.endMs);
              }),
              personalLearningProvider.overrideWith(
                (ref, key) async => const PersonalLearningSnapshot(),
              ),
              learningNotesProvider.overrideWith(
                (ref, key) async => learningNotes,
              ),
            ],
            audioEngineProvider.overrideWithValue(audio),
            speechPlaybackProvider.overrideWithValue(
              SpeechPlayback(audio, _FixtureSpeech()),
            ),
            dictionaryRepositoryProvider.overrideWith(
              (ref) async => _FixtureDictionaryRepository(),
            ),
            savedDictionaryWordsProvider.overrideWith(
              (ref) async => savedWords,
            ),
            updateSavedDictionaryWordProvider.overrideWith((ref) {
              return (word, {required save, context}) async {
                savedOriginalContext = context;
              };
            }),
            bookmarkRepositoryProvider.overrideWith((ref) async => bookmarks),
            progressRepositoryProvider.overrideWith((ref) async => progress),
            audioMediaSessionProvider.overrideWith((ref) async => mediaSession),
            materialPlaybackLoaderProvider.overrideWith(
              (ref) async => _FixedLoader(
                MaterialPlaybackBundle(
                  material: material,
                  source: MediaSource(materialId: material.id, uri: mediaUri),
                  subtitleTracks: tracks,
                ),
              ),
            ),
            materialRepositoryProvider.overrideWith(
              (ref) async => _FakeMaterialRepository(material, tracks),
            ),
          ],
          child: MaterialApp(
            theme: EditorialTheme.light,
            darkTheme: EditorialTheme.dark,
            themeMode: themeMode,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: textScaler),
              child: child!,
            ),
            home: PlayerPage(material: material),
          ),
        );
  });

  tearDown(() async {
    await audio.dispose();
  });

  Future<void> loadLearningFixture(WidgetTester tester) async {
    enableLearningNotes = true;
    await tester.runAsync(() async {
      final db = LocalDatabase(NativeDatabase.memory());
      try {
        final owner = AccountScope(material.ownerId);
        await seed(db, owner, material.id, offset: 250);
        final repo = SqliteLearningContentRepository(
          scope: owner,
          database: db,
        );
        await repo.publish(material.id, original());
        tracks = await SqliteSubtitleTrackStore(
          owner,
          db,
        ).listSubtitleTracks(material.id);
        final snapshot = await repo.current(material.id);
        final english = tracks.singleWhere((t) => t.languageTag == 'en');
        final chinese = tracks.singleWhere((t) => t.languageTag == 'zh-TW');
        learningIndex = LearningPlaybackIndex.build(snapshot, english, chinese);
        learningNotes = projectLearningNotes(
          snapshot: snapshot,
          materialTitle: material.title,
          history: await repo.history(material.id),
          pendingCount: 0,
        );
      } finally {
        await db.close();
      }
    });
    expect(learningIndex, isNotNull);
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();
  }

  Future<void> drainClipEvents(
    WidgetTester tester,
    ProviderContainer container,
  ) async {
    // The fake engine is created in setUp (outside the widget fake clock).
    // Yield to its real event queue as well as flushing Flutter's fake clock.
    for (
      var i = 0;
      i < 20 && container.read(playerViewModelProvider).learningClipKey != null;
      i++
    ) {
      await tester.runAsync(() async {
        await Future<void>.delayed(Duration.zero);
      });
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  testWidgets(
    'learning highlights remain visible while the playback index refreshes',
    (tester) async {
      await loadLearningFixture(tester);

      final cueFinder = find.text('Dr. Lee will come');
      TextSpan underlinedSpan() {
        final text = tester.widget<Text>(cueFinder);
        return (text.textSpan! as TextSpan).children!
            .whereType<TextSpan>()
            .firstWhere(
              (span) => span.style?.decoration == TextDecoration.underline,
            );
      }

      expect(underlinedSpan().text, isNotEmpty);
      final request = (
        ownerId: material.ownerId,
        cloudUid: 'owner-1',
        materialId: material.id,
        english: tracks.singleWhere((track) => track.languageTag == 'en'),
        chinese: tracks.singleWhere((track) => track.languageTag == 'zh-TW'),
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(PlayerPage)),
      );
      pendingIndexRefresh = Completer<LearningPlaybackIndex?>();
      container.invalidate(learningPlaybackIndexProvider(request));
      await tester.pump();

      expect(indexLoads, 2);
      expect(underlinedSpan().text, isNotEmpty);

      pendingIndexRefresh!.complete(learningIndex);
      await tester.pumpAndSettle();
      expect(underlinedSpan().text, isNotEmpty);
    },
  );

  testWidgets(
    'T-LC-05 highlighted cross-cue expression opens exact note, dictionary and clip restore coexist',
    (tester) async {
      await loadLearningFixture(tester);
      audio.advanceTo(1800);
      await tester.pumpAndSettle();
      final cue = find.text('Dr. Lee will come');
      final paragraph = tester.renderObject<RenderParagraph>(cue);
      final raw = 'Dr. Lee will come';
      final rect = paragraph
          .getBoxesForSelection(
            TextSelection(
              baseOffset: raw.indexOf('come'),
              extentOffset: raw.length,
            ),
          )
          .single
          .toRect();
      final point = paragraph.localToGlobal(rect.center);
      await tester.longPressAt(point);
      await tester.pumpAndSettle();
      expect(find.byTooltip('關閉單字查詢'), findsOneWidget);
      await tester.tap(find.byTooltip('關閉單字查詢'));
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(PlayerPage)),
      );
      final vm = container.read(playerViewModelProvider.notifier);
      await vm.setCuePlaybackMode(CuePlaybackMode.repeatCue);
      await vm.seekTo(1800);
      await tester.pumpAndSettle();
      expect(audio.snapshot.currentLoop, isNotNull);
      final seeks = audio.seekCalls;
      final row = tester.renderObject<RenderParagraph>(cue);
      final location = row.localToGlobal(
        row
            .getBoxesForSelection(
              TextSelection(
                baseOffset: raw.indexOf('come'),
                extentOffset: raw.length,
              ),
            )
            .single
            .toRect()
            .center,
      );
      await tester.tapAt(location);
      await tester.pumpAndSettle();
      expect(audio.seekCalls, seeks);
      expect(find.text('come under fire'), findsOneWidget);
      final button = find.text('播放字幕原音（整句）');
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      expect(find.text('點選的字幕原句'), findsOneWidget);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(clipRequests, 1);
      expect(audio.snapshot.positionMs, 1250);
      expect(audio.snapshot.currentLoop, isNull);
      expect(find.text('停止原音'), findsOneWidget);
      expect(
        container.read(playerViewModelProvider).learning!.playbackMode,
        CuePlaybackMode.repeatCue,
      );
      audio.advanceTo(6250);
      await drainClipEvents(tester, container);
      expect(audio.snapshot.positionMs, 1800);
      expect(audio.snapshot.playing, isTrue);
      expect(audio.snapshot.currentLoop!.startMs, 1250);
      expect(audio.snapshot.currentLoop!.endMs, 3250);
      expect(progress.checkpoints.where((p) => p.positionMs == 6250), isEmpty);
      expect(indexLoads, 1);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byTooltip('本句學習重點'), findsWidgets);
    },
  );

  testWidgets(
    'T-LC-05 current cue filter follows player without repository reload; masking hides learning entry',
    (tester) async {
      await loadLearningFixture(tester);
      audio.advanceTo(1800);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('學習筆記'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('跟隨目前播放字幕'));
      await tester.pumpAndSettle();
      expect(find.text('單字 (0)'), findsOneWidget);
      audio.advanceTo(4200);
      await tester.pumpAndSettle();
      expect(find.text('單字 (1)'), findsOneWidget);
      expect(find.text('fire'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(indexLoads, 1);
      await tester.tap(find.byTooltip('精聽'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('本句學習重點'), findsNothing);
      await tester.tap(find.byTooltip('退出精聽'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('本句學習重點'), findsWidgets);
    },
  );

  testWidgets(
    'T-LC-05 seeking cancels preview, lifecycle stops without leaking clip progress',
    (tester) async {
      await loadLearningFixture(tester);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(PlayerPage)),
      );
      final vm = container.read(playerViewModelProvider.notifier);
      await vm.seekTo(1800);
      await vm.togglePlayback();
      await tester.pumpAndSettle();
      final task = vm.playLearningClip(
        material.id,
        'clip',
        TimeRange(3250, 6250),
        authorized: () => true,
      );
      await tester.pumpAndSettle();
      expect(audio.snapshot.positionMs, 3250);
      final seek = vm.seekTo(9000);
      await drainClipEvents(tester, container);
      await seek;
      await tester.pumpAndSettle();
      expect(await task, isFalse);
      expect(audio.snapshot.positionMs, 9000);
      expect(audio.snapshot.playing, isFalse);
      expect(container.read(playerViewModelProvider).learningClipKey, isNull);
      await vm.togglePlayback();
      final second = vm.playLearningClip(
        material.id,
        'clip',
        TimeRange(1250, 6250),
        authorized: () => true,
      );
      await tester.pumpAndSettle();
      final exit = vm.onLifecycleExit();
      await drainClipEvents(tester, container);
      await exit;
      await tester.pumpAndSettle();
      expect(await second, isFalse);
      expect(audio.snapshot.positionMs, 9000);
      expect(audio.snapshot.playing, isFalse);
      expect(progress.checkpoints.last.positionMs, 9000);
    },
  );

  testWidgets('subtitle sheet exposes manual import and inactive tools', (
    tester,
  ) async {
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('字幕設定'));
    await tester.pumpAndSettle();

    expect(find.byTooltip('AI 語音辨識（尚未提供）'), findsOneWidget);
    expect(find.byTooltip('手動匯入 SRT'), findsOneWidget);
    expect(find.byTooltip('字幕樣式'), findsOneWidget);
    expect(find.text('英文'), findsWidgets);
    expect(find.text('中文'), findsWidgets);
  });

  testWidgets(
    'long pressing an English cue opens the dictionary without playing',
    (tester) async {
      tracks[0] = tracks[0].copyWith(offsetMs: 250);
      await tester.pumpWidget(buildApp());
      await tester.pumpAndSettle();
      final cue = find.text('A sentence to learn.');
      final paragraph = tester.renderObject<RenderParagraph>(cue);
      final wordBounds = paragraph
          .getBoxesForSelection(
            const TextSelection(baseOffset: 2, extentOffset: 10),
          )
          .single
          .toRect();
      final at = paragraph.localToGlobal(wordBounds.center);
      await tester.longPressAt(at);
      await tester.pumpAndSettle();
      expect(find.byTooltip('關閉單字查詢'), findsOneWidget);
      expect(audio.snapshot.playing, isFalse);
      await tester.tap(find.text('加入單字庫'));
      await tester.pumpAndSettle();
      expect(savedOriginalContext?.materialId, material.id);
      expect(savedOriginalContext?.materialTitle, material.title);
      expect(savedOriginalContext?.startMs, 1250);
      expect(savedOriginalContext?.endMs, 2750);
      expect(savedOriginalContext?.english, 'A sentence to learn.');
      expect(savedOriginalContext?.translations, ['一句練習句。']);
      await tester.tap(find.byTooltip('關閉單字查詢'));
      await tester.pumpAndSettle();
      await tester.tapAt(at);
      await tester.pumpAndSettle();
      expect(audio.snapshot.playing, isTrue);
      expect(find.byTooltip('關閉單字查詢'), findsNothing);
    },
  );

  testWidgets(
    'shows the full bilingual transcript before the first cue plays',
    (tester) async {
      await tester.pumpWidget(buildApp());
      await tester.pumpAndSettle();

      expect(find.text('逐句字幕'), findsOneWidget);
      expect(find.text('A sentence to learn.'), findsOneWidget);
      expect(find.text('一句練習句。'), findsOneWidget);
      expect(
        find.byWidgetPredicate((w) => w is SubtitleCueCard && w.active),
        findsNothing,
      );
    },
  );

  testWidgets('renders an already-imported bilingual cue from one SRT track', (
    tester,
  ) async {
    tracks = [
      _track(
        id: 'bilingual-track',
        language: 'en',
        selected: true,
        cues: const [
          SubtitleCue(
            id: 'bilingual-1',
            sequence: 1,
            startMs: 0,
            endMs: 2000,
            text: 'So, imagine this scenario.\n我想請你想像這個情境。',
          ),
        ],
      ),
    ];
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();

    expect(find.text('So, imagine this scenario.'), findsOneWidget);
    expect(find.text('我想請你想像這個情境。'), findsOneWidget);
  });

  testWidgets('keeps the playing sentence inside the transcript viewport', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 700);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tracks = [
      _track(
        id: 'long-track',
        language: 'en',
        selected: true,
        cues: [
          for (var index = 0; index < 40; index++)
            SubtitleCue(
              id: 'long-$index',
              sequence: index + 1,
              startMs: (index + 1) * 1000,
              endMs: (index + 1) * 1000 + 900,
              text: 'Sentence number $index.',
            ),
        ],
      ),
    ];
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();

    audio.advanceTo(28000);
    await tester.pumpAndSettle();

    final activeRect = tester.getRect(
      find.byWidgetPredicate((w) => w is SubtitleCueCard && w.active),
    );
    final viewportRect = tester.getRect(
      find.byKey(const ValueKey('subtitleTranscriptList')),
    );
    expect(viewportRect.contains(activeRect.topLeft), isTrue);
    expect(viewportRect.contains(activeRect.bottomRight), isTrue);
    expect(find.text('Sentence number 27.'), findsOneWidget);

    audio.advanceTo(39000);
    await tester.pumpAndSettle();
    final nextActiveRect = tester.getRect(
      find.byWidgetPredicate((w) => w is SubtitleCueCard && w.active),
    );
    final nextViewportRect = tester.getRect(
      find.byKey(const ValueKey('subtitleTranscriptList')),
    );
    expect(nextViewportRect.contains(nextActiveRect.topLeft), isTrue);
    expect(nextViewportRect.contains(nextActiveRect.bottomRight), isTrue);
    expect(find.text('Sentence number 38.'), findsOneWidget);
  });

  for (final scenario in [
    (name: 'narrow phone', size: const Size(320, 700), scale: 1.0),
    (name: 'wide desktop', size: const Size(1280, 720), scale: 1.0),
    (name: 'large text', size: const Size(390, 844), scale: 1.8),
    (name: 'compact with large text', size: const Size(320, 600), scale: 1.8),
    (name: 'medium breakpoint', size: const Size(600, 720), scale: 1.3),
    (name: 'expanded breakpoint', size: const Size(900, 720), scale: 1.0),
    (name: 'double text size', size: const Size(390, 844), scale: 2.0),
  ]) {
    testWidgets('renders ${scenario.name} without layout exceptions', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = scenario.size;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        buildApp(
          textScaler: TextScaler.linear(scenario.scale),
          themeMode: scenario.scale >= 1.3 ? ThemeMode.dark : ThemeMode.light,
        ),
      );
      await tester.pumpAndSettle();
      audio.advanceTo(1800);
      await tester.pumpAndSettle();

      expect(find.text('A lesson'), findsOneWidget);
      expect(find.text('0:01'), findsOneWidget);
      expect(find.text('1:00'), findsOneWidget);
      expect(find.byTooltip('字幕設定').hitTestable(), findsOneWidget);
      expect(
        find.byKey(const ValueKey('subtitleTranscriptList')),
        findsOneWidget,
      );
      final playCenter = tester.getCenter(
        find.byKey(const ValueKey('primaryPlayPauseButton')),
      );
      expect(playCenter.dx, closeTo(scenario.size.width / 2, 1));
      expect(find.byTooltip('重播本句 (S)'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('timeline shows the current buffered position independently', (
    tester,
  ) async {
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();
    final slider = find.byKey(const ValueKey('playbackPositionSlider'));
    audio.advanceTo(15000);
    audio.setBufferedPosition(35000);
    await tester.pumpAndSettle();

    expect(tester.widget<Slider>(slider).value, 15000);
    expect(tester.widget<Slider>(slider).secondaryTrackValue, 35000);
    expect(audio.seekCalls, 0);

    audio.setBufferedPosition(45000);
    await tester.pumpAndSettle();
    expect(tester.widget<Slider>(slider).secondaryTrackValue, 45000);

    audio.setBufferedPosition(12000);
    await tester.pumpAndSettle();
    expect(tester.widget<Slider>(slider).secondaryTrackValue, 12000);
    expect(tester.takeException(), isNull);
  });

  testWidgets('previewing the timeline seeks only when released', (
    tester,
  ) async {
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();
    final slider = find.byKey(const ValueKey('playbackPositionSlider'));
    final gesture = await tester.startGesture(tester.getCenter(slider));
    await gesture.moveBy(const Offset(40, 0));
    await tester.pump();

    expect(find.text('0:00'), findsNothing);
    expect(audio.seekCalls, 0);

    await gesture.up();
    await tester.pumpAndSettle();
    expect(audio.seekCalls, 1);
    expect(audio.snapshot.positionMs, greaterThan(0));
  });

  testWidgets(
    'current sentence play button resumes and pauses without seeking',
    (tester) async {
      await tester.pumpWidget(buildApp());
      await tester.pumpAndSettle();
      audio.advanceTo(1800);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('播放本句'));
      await tester.pumpAndSettle();
      expect(audio.seekCalls, 0);
      expect(audio.snapshot.playing, isTrue);
      expect(audio.snapshot.positionMs, 1800);
      await tester.tap(find.byTooltip('暫停本句'));
      await tester.pumpAndSettle();
      expect(audio.snapshot.playing, isFalse);
      expect(audio.snapshot.positionMs, 1800);
    },
  );

  testWidgets('pause-after-cue mode stops at sentence boundary', (
    tester,
  ) async {
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();
    audio.advanceTo(1800);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('播放模式'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('逐句暫停'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('播放本句'));
    await tester.pumpAndSettle();
    expect(audio.snapshot.playing, isTrue);
    audio.advanceTo(2600);
    await tester.pumpAndSettle();
    expect(audio.snapshot.playing, isFalse);
  });

  testWidgets('resumes confirmed canonical progress only on normal open', (
    tester,
  ) async {
    progress.savedCanonical = CanonicalProgress(
      checkpoint: ProgressCheckpoint(
        stream: (
          ownerId: material.ownerId,
          materialId: material.id,
          deviceId: 'other-device',
          sessionId: 'previous-session',
        ),
        positionMs: 12000,
        state: CheckpointState.paused,
        sequence: 4,
        baseRevision: 7,
      ),
      revision: 7,
    );
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();
    expect(mediaSession.id, material.id);
    expect(mediaSession.title, material.title);
    expect(audio.snapshot.positionMs, 12000);
    expect(audio.seekCalls, 1);
    await progress.mergeRemoteCanonical(
      checkpoint: ProgressCheckpoint(
        stream: (
          ownerId: material.ownerId,
          materialId: material.id,
          deviceId: 'remote-device',
          sessionId: 'remote-session',
        ),
        positionMs: 25000,
        state: CheckpointState.paused,
        sequence: 1,
        baseRevision: 8,
      ),
      revision: 8,
      nowMs: DateTime.utc(2026).millisecondsSinceEpoch,
    );
    await tester.pump();
    expect(audio.snapshot.positionMs, 12000);
    expect(audio.seekCalls, 1);
  });

  testWidgets('changing subtitle visibility preserves playback position', (
    tester,
  ) async {
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();
    audio.advanceTo(1800);
    await tester.pump();

    await tester.tap(find.byTooltip('字幕設定'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('只顯示英文'));
    await tester.pumpAndSettle();

    expect(audio.snapshot.positionMs, 1800);
    expect(find.text('A sentence to learn.'), findsOneWidget);
    expect(find.text('一句練習句。'), findsNothing);
    expect(audio.seekCalls, 0);
  });

  testWidgets(
    'T-LC-06 player opens notes without seeking and blocks intensive access',
    (tester) async {
      enableLearningNotes = true;
      await tester.pumpWidget(buildApp());
      await tester.pumpAndSettle();
      audio.advanceTo(1800);
      await tester.pumpAndSettle();
      final entry = find.byTooltip('學習筆記');
      expect(entry, findsOneWidget);
      await tester.tap(entry);
      await tester.pumpAndSettle();
      expect(find.textContaining('尚未匯入學習教材'), findsOneWidget);
      expect(audio.seekCalls, 0);
      expect(audio.snapshot.positionMs, 1800);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('A sentence to learn.'), findsOneWidget);
      await tester.tap(find.byTooltip('精聽'));
      await tester.pumpAndSettle();
      final disabled = find.byTooltip('離開精聽或顯示字幕後可開啟學習筆記');
      expect(disabled, findsOneWidget);
      expect(
        tester
            .widget<IconButton>(
              find.ancestor(of: disabled, matching: find.byType(IconButton)),
            )
            .onPressed,
        isNull,
      );
      expect(find.text('A sentence to learn.'), findsNothing);
      await tester.tap(find.byTooltip('退出精聽'));
      await tester.pumpAndSettle();
      expect(entry, findsOneWidget);
      expect(audio.seekCalls, 0);
    },
  );

  testWidgets('hide and intensive reveal use the same subtitle visibility', (
    tester,
  ) async {
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();
    audio.advanceTo(1800);
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('字幕設定'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('隱藏'));
    await tester.pumpAndSettle();
    expect(find.text('A sentence to learn.'), findsNothing);
    expect(find.text('一句練習句。'), findsNothing);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    await tester.tap(find.text('雙語'));
    await tester.pumpAndSettle();
    expect(find.text('一句練習句。'), findsOneWidget);

    await tester.tap(find.byTooltip('精聽'));
    await tester.pumpAndSettle();
    expect(find.text('A sentence to learn.'), findsNothing);
    expect(find.text('一句練習句。'), findsNothing);
    await tester.tap(find.widgetWithText(ActionChip, '顯示英文'));
    await tester.pumpAndSettle();
    expect(find.text('A sentence to learn.'), findsOneWidget);
    expect(find.text('一句練習句。'), findsNothing);
    await tester.tap(find.widgetWithText(ActionChip, '顯示中文'));
    await tester.pumpAndSettle();
    expect(find.text('一句練習句。'), findsOneWidget);
    expect(audio.seekCalls, 0);
    await tester.tap(find.byTooltip('退出精聽'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('精聽'), findsOneWidget);
    expect(find.text('A sentence to learn.'), findsOneWidget);
    expect(find.text('一句練習句。'), findsOneWidget);
  });

  testWidgets(
    'individual translation toggles without seeking or revealing intensive answers',
    (tester) async {
      await tester.pumpWidget(buildApp());
      await tester.pumpAndSettle();
      audio.advanceTo(1800);
      await tester.pumpAndSettle();
      await tester.tap(find.text('英文'));
      await tester.pumpAndSettle();
      expect(find.text('一句練習句。'), findsNothing);
      await tester.tap(find.byTooltip('顯示本句翻譯'));
      await tester.pumpAndSettle();
      expect(find.text('一句練習句。'), findsOneWidget);
      expect(audio.seekCalls, 0);
      await tester.tap(find.byTooltip('隱藏本句翻譯'));
      await tester.pumpAndSettle();
      expect(find.text('一句練習句。'), findsNothing);
      await tester.tap(find.byTooltip('顯示本句翻譯'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('精聽'));
      await tester.pumpAndSettle();
      expect(find.text('一句練習句。'), findsNothing);
      expect(find.byTooltip('顯示本句翻譯'), findsNothing);
      expect(find.byTooltip('隱藏本句翻譯'), findsNothing);
      await tester.tap(find.byTooltip('退出精聽'));
      await tester.pumpAndSettle();
      expect(find.text('一句練習句。'), findsNothing);
    },
  );

  testWidgets(
    'saved words highlight only exact words and update when provider invalidates',
    (tester) async {
      savedWords = [
        SavedDictionaryWord(
          word: await _FixtureDictionaryRepository().lookupWord('SENTENCE'),
        ),
        SavedDictionaryWord(
          word: await _FixtureDictionaryRepository().lookupWord('learned'),
        ),
      ];
      await tester.pumpWidget(buildApp());
      await tester.pumpAndSettle();
      TextSpan spanFor(String word) {
        final text = tester.widget<Text>(find.text('A sentence to learn.'));
        final root = text.textSpan! as TextSpan;
        return root.children!.whereType<TextSpan>().firstWhere(
          (s) => s.text == word,
        );
      }

      expect(spanFor('sentence').style?.backgroundColor, isNotNull);
      expect(spanFor('learn').style?.backgroundColor, isNull);
      savedWords = [];
      final container = ProviderScope.containerOf(
        tester.element(find.byType(PlayerPage)),
      );
      container.invalidate(savedDictionaryWordsProvider);
      await tester.pumpAndSettle();
      expect(spanFor('sentence').style?.backgroundColor, isNull);
    },
  );

  testWidgets('subtitle style opens, saves preferences and applies font size', (
    tester,
  ) async {
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('字幕設定'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('字幕樣式'));
    await tester.pumpAndSettle();
    final slider = find.byKey(const ValueKey('英文字體'));
    await tester.ensureVisible(slider);
    await tester.tapAt(tester.getCenter(slider));
    await tester.pumpAndSettle();
    final save = find.text('儲存字幕樣式');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(PlayerPage)),
    );
    final style = await container.read(subtitleStyleProvider.future);
    expect(style.englishSize, isNot(19));
    final stored = await SharedPreferences.getInstance();
    expect(stored.getString('player.subtitle_style.v1'), isNotNull);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    final text = tester.widget<Text>(find.text('A sentence to learn.'));
    expect((text.textSpan! as TextSpan).style?.fontSize, style.englishSize);
  });

  testWidgets('current cue can be bookmarked and removed', (tester) async {
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();
    audio.advanceTo(1800);
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('收藏本句'));
    await tester.pumpAndSettle();
    expect(await bookmarks.listBookmarks(), hasLength(1));
    expect(find.byTooltip('移除收藏'), findsOneWidget);

    await tester.tap(find.byTooltip('移除收藏'));
    await tester.pumpAndSettle();
    expect(await bookmarks.listBookmarks(), isEmpty);
  });

  testWidgets('favorites resolve updated subtitles and start that cue', (
    tester,
  ) async {
    const oldTrack = 'old-en-track';
    final saved = await bookmarks.addBookmark(
      Bookmark(
        id: 'saved-bookmark',
        ownerId: material.ownerId,
        materialId: material.id,
        anchor: const BookmarkCueAnchor(
          trackId: oldTrack,
          trackRevision: 1,
          languageTag: 'en',
          cueId: 'old-cue',
          cueText: 'A sentence to learn.',
          startMs: 1000,
          endMs: 2500,
        ),
        createdAt: DateTime.utc(2026),
      ),
    );
    expect(saved.id, 'saved-bookmark');
    final latestTrack = _track(
      id: 'current-en-track',
      language: 'en',
      selected: true,
      revision: 2,
      cues: const [
        SubtitleCue(
          id: 'current-cue',
          sequence: 7,
          startMs: 3000,
          endMs: 4500,
          text: 'A sentence to learn.',
        ),
      ],
    );
    final library = _FakeMaterialRepository(material, [latestTrack]);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          audioEngineProvider.overrideWithValue(audio),
          bookmarkRepositoryProvider.overrideWith((ref) async => bookmarks),
          progressRepositoryProvider.overrideWith((ref) async => progress),
          audioMediaSessionProvider.overrideWith((ref) async => mediaSession),
          materialRepositoryProvider.overrideWith((ref) async => library),
          materialPlaybackLoaderProvider.overrideWith(
            (ref) async => _FixedLoader(
              MaterialPlaybackBundle(
                material: material,
                source: MediaSource(materialId: material.id, uri: mediaUri),
                subtitleTracks: [latestTrack],
              ),
            ),
          ),
        ],
        child: const MaterialApp(home: BookmarksPage()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('A sentence to learn.'), findsOneWidget);
    expect(find.text(material.title), findsOneWidget);

    await tester.tap(find.text('A sentence to learn.'));
    for (var frame = 0; frame < 10 && audio.seekCalls == 0; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(find.text('無法開啟教材'), findsNothing);
    expect(audio.seekCalls, 1);
    expect(audio.playCalls, 1);
    expect(audio.snapshot.positionMs, 3000);
  });
  for (final sample in [
    (name: 'desktop_light', size: const Size(900, 640), mode: ThemeMode.light),
    (name: 'mobile_dark', size: const Size(390, 844), mode: ThemeMode.dark),
  ]) {
    testWidgets('editorial golden ${sample.name}', (tester) async {
      await tester.runAsync(() async {
        for (final entry in {
          'Inter': 'Inter.ttf',
          'Source Serif 4': 'SourceSerif4.ttf',
          'Noto Sans TC': 'NotoSansTC.ttf',
          'MaterialIcons': 'fonts/MaterialIcons-Regular.otf',
        }.entries) {
          final asset = entry.key == 'MaterialIcons'
              ? entry.value
              : 'assets/fonts/${entry.value}';
          final loader = FontLoader(entry.key)..addFont(rootBundle.load(asset));
          await loader.load();
        }
      });
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = sample.size;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final english = [
        'Learning a language takes practice.',
        'Consistency is the key to progress.',
        'Make time for curiosity.',
        'Listen closely and enjoy the process.',
      ];
      final chinese = [
        '學習一門語言需要練習。',
        '持之以恆是進步的關鍵。',
        '為好奇心留下一點時間。',
        '仔細聆聽，享受學習的過程。',
      ];
      tracks[0] = _track(
        id: 'en-track',
        language: 'en',
        selected: true,
        cues: [
          for (var i = 0; i < english.length; i++)
            SubtitleCue(
              id: 'gold-en-$i',
              sequence: i + 1,
              startMs: 1000 + i * 4000,
              endMs: 4000 + i * 4000,
              text: english[i],
            ),
        ],
      );
      tracks[1] = _track(
        id: 'zh-track',
        language: 'zh-TW',
        selected: true,
        cues: [
          for (var i = 0; i < chinese.length; i++)
            SubtitleCue(
              id: 'gold-zh-$i',
              sequence: i + 1,
              startMs: 1000 + i * 4000,
              endMs: 4000 + i * 4000,
              text: chinese[i],
            ),
        ],
      );
      savedWords = [
        SavedDictionaryWord(
          word: Word(
            word: 'progress',
            pronunciations: const WordPronunciations(),
            entries: const [],
          ),
        ),
      ];
      await tester.pumpWidget(buildApp(themeMode: sample.mode));
      await tester.pumpAndSettle();
      audio.advanceTo(5600);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(PlayerPage),
        matchesGoldenFile('goldens/editorial_${sample.name}.png'),
      );
    });
  }
}

SubtitleTrack _track({
  required String id,
  required String language,
  required bool selected,
  int revision = 1,
  required List<SubtitleCue> cues,
}) => SubtitleTrack(
  id: id,
  ownerId: 'owner-1',
  materialId: 'material-1',
  languageTag: language,
  sourceName: '$language.srt',
  originalBytes: const [],
  revision: revision,
  offsetMs: 0,
  selectionMode: SubtitleSelectionMode.automatic,
  isSelected: selected,
  cues: cues,
);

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

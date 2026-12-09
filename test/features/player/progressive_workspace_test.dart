import 'dart:async';

import 'package:english_learning_player/core/audio/audio_engine.dart';
import 'package:english_learning_player/core/audio/audio_engine_provider.dart';
import 'package:english_learning_player/core/audio/audio_media_session_provider.dart';
import 'package:english_learning_player/core/audio/audio_media_session_port.dart';
import 'package:english_learning_player/features/bookmarks/bookmark_repository.dart';
import 'package:english_learning_player/core/db/account_scope.dart';
import 'package:english_learning_player/core/sync/sync_contracts.dart';
import 'package:english_learning_player/core/db/account_database_providers.dart';
import 'package:english_learning_player/core/design_system/editorial_theme.dart';
import 'package:english_learning_player/features/bookmarks/bookmark_dependencies.dart';
import 'package:english_learning_player/features/dictionary/dictionary_dependencies.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_notes.dart';
import 'package:english_learning_player/features/learning_content/domain/personal_learning.dart';
import 'package:english_learning_player/features/learning_content/learning_notes_view_model.dart';
import 'package:english_learning_player/features/learning_content/learning_playback_dependencies.dart';
import 'package:english_learning_player/features/learning_content/personal_learning_view_model.dart';
import 'package:english_learning_player/features/library/material_repository.dart';
import 'package:english_learning_player/features/player/player_dependencies.dart';
import 'package:english_learning_player/features/player/player_page.dart';
import 'package:english_learning_player/features/player/player_view_model.dart';
import 'package:english_learning_player/features/player/services/material_playback_loader.dart';
import 'package:english_learning_player/features/progress/progress_dependencies.dart';
import 'package:english_learning_player/features/progress/domain/progress_models.dart';
import 'package:english_learning_player/features/subtitles/domain/subtitle_models.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../fakes/fake_audio_engine.dart';
import '../../fakes/fake_audio_media_session.dart';
import '../../fakes/fake_bookmark_repository.dart';
import '../../fakes/fake_progress_repository.dart';

final _scope = NotifierProvider<_Scope, AccountScope>(_Scope.new);

class _Scope extends Notifier<AccountScope> {
  @override
  AccountScope build() => AccountScope('owner-1');
  void switchAccount() => state = AccountScope('owner-2');
}

final _material = LearningMaterial(
  id: 'lesson',
  ownerId: 'owner-1',
  title: 'Progressive workspace',
  audioAssetId: 'audio',
  status: MaterialStatus.cloudReady,
  createdAt: DateTime.utc(2026),
  hasOfflineAudio: false,
  durationMs: 60000,
);
final _uri = Uri.parse('https://fixture.invalid/lesson.m4a');
final _tracks = [
  for (final (lang, txt) in [
    ('en', 'Local or downloaded subtitle.'),
    ('zh-TW', '本機或已下載的字幕。'),
  ])
    SubtitleTrack(
      id: lang,
      ownerId: _material.ownerId,
      materialId: _material.id,
      languageTag: lang,
      sourceName: 'fixture.srt',
      originalBytes: [1],
      revision: 1,
      offsetMs: 0,
      selectionMode: SubtitleSelectionMode.manual,
      isSelected: true,
      cues: [
        SubtitleCue(
          id: 'cue-$lang',
          sequence: 1,
          startMs: 1000,
          endMs: 5000,
          text: txt,
        ),
      ],
    ),
];

final class _ControlledLoader implements ProgressivePlaybackLoader {
  _ControlledLoader({required bool cached}) : tracks = cached ? _tracks : [];
  List<SubtitleTrack> tracks;
  bool localSource = false;
  Completer<void> audio = Completer<void>();
  Completer<void> subtitles = Completer<void>();
  Completer<void> learning = Completer<void>();
  Completer<void> progress = Completer<void>();
  int opens = 0, subtitleCalls = 0, learningCalls = 0, released = 0;
  @override
  Future<MaterialPlaybackBundle> load(LearningMaterial m) =>
      throw StateError('legacy path used');
  @override
  Future<List<SubtitleTrack>> readSubtitles(LearningMaterial m) async =>
      tracks.where((track) => track.materialId == m.id).toList();
  @override
  Future<MediaSource> openAudio(LearningMaterial m) async {
    opens++;
    await audio.future;
    return MediaSource(
      materialId: m.id,
      uri: _uri,
      isLocal: localSource,
      release: () {
        released++;
      },
    );
  }

  @override
  Future<void> refreshSubtitles(
    LearningMaterial m, {
    required void Function() onDownload,
  }) async {
    subtitleCalls++;
    if (tracks.isEmpty) onDownload();
    await subtitles.future;
    tracks = _tracks;
  }

  @override
  Future<void> refreshLearning(LearningMaterial m) async {
    learningCalls++;
    await learning.future;
  }

  @override
  Future<void> refreshProgress(LearningMaterial m) => progress.future;
}

void main() {
  late _ControlledLoader loader;
  late FakeAudioEngine audio;
  late FakeProgressRepository progress;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    audio = FakeAudioEngine({_uri: 60000});
    progress = FakeProgressRepository();
  });
  tearDown(() async {
    await audio.dispose();
  });

  Future<ProviderContainer> mount(
    WidgetTester tester, {
    required bool cached,
    bool progressPending = false,
    Completer<AudioMediaSessionPort>? mediaPending,
    Completer<BookmarkRepository>? bookmarksPending,
    Duration sourceBudget = const Duration(seconds: 20),
    double width = 393,
    double height = 661,
  }) async {
    loader = _ControlledLoader(cached: cached);
    if (!progressPending) loader.progress.complete();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, height);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          accountScopeProvider.overrideWith((ref) => ref.watch(_scope)),
          audioEngineProvider.overrideWithValue(audio),
          audioMediaSessionProvider.overrideWith(
            (ref) async => mediaPending == null
                ? FakeAudioMediaSession()
                : await mediaPending.future,
          ),
          progressRepositoryProvider.overrideWith((ref) async => progress),
          bookmarkRepositoryProvider.overrideWith(
            (ref) async => bookmarksPending == null
                ? FakeBookmarkRepository()
                : await bookmarksPending.future,
          ),
          materialPlaybackLoaderProvider.overrideWith((ref) async => loader),
          playerSourceOpenBudgetProvider.overrideWithValue(sourceBudget),
          // Test the optional bounded wait without changing production zero-wait.
          playerRemoteResumeBudgetProvider.overrideWithValue(
            const Duration(seconds: 1),
          ),
          savedDictionaryWordsProvider.overrideWith((ref) async => []),
          learningPlaybackIndexProvider.overrideWith((ref, key) async => null),
          learningNotesProvider.overrideWith(
            (ref, key) async => const LearningNotesState(),
          ),
          personalLearningProvider.overrideWith(
            (ref, key) async => const PersonalLearningSnapshot(),
          ),
        ],
        child: MaterialApp(
          theme: EditorialTheme.light,
          home: PlayerPage(material: _material),
        ),
      ),
    );
    await tick(tester);
    return ProviderScope.containerOf(tester.element(find.byType(PlayerPage)));
  }

  PlayerViewState current(ProviderContainer c) =>
      c.read(playerViewModelProvider);
  IconButton playButton(WidgetTester t) => t.widget<IconButton>(
    find.byKey(const ValueKey('primaryPlayPauseButton')),
  );
  Future<void> finish(WidgetTester t) async {
    if (!loader.learning.isCompleted) loader.learning.complete();
    await tick(t);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  }

  testWidgets(
    'cached subtitle appears before audio and background learning, workspace stays interactive',
    (t) async {
      final c = await mount(t, cached: true);
      expect(find.text('逐句字幕'), findsOneWidget);
      expect(find.text('Local or downloaded subtitle.'), findsOneWidget);
      expect(find.text('字幕已就緒 · 正在準備音訊'), findsOneWidget);
      expect(current(c).isLoading, isTrue);
      expect(current(c).subtitlePhase, SubtitleLoadPhase.ready);
      expect(playButton(t).onPressed, isNull);
      expect(current(c).openTimingsMs, contains('subtitleVisible'));
      await t.tap(find.text('單字片語'));
      await tick(t);
      expect(find.text('目前可閱讀教材，原音控制尚未就緒'), findsOneWidget);
      await t.tap(find.text('逐句字幕'));
      await tick(t);
      loader.audio.complete();
      await tick(t);
      expect(current(c).isReady, isTrue);
      expect(current(c).learningSyncing, isTrue);
      expect(loader.learningCalls, 0);
      loader.subtitles.complete();
      await tick(t);
      expect(loader.learningCalls, 1);
      expect(current(c).isReady, isTrue);
      expect(current(c).learningSyncing, isTrue);
      await finish(t);
      expect(current(c).openTimingsMs, contains('learningSyncSettled'));
    },
  );
  testWidgets(
    'audio can play before remote subtitles; late attach does not seek or restart',
    (t) async {
      final c = await mount(t, cached: false);
      expect(find.text('字幕檔下載中，請稍候…'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('primaryPlayPauseButton')),
        findsOneWidget,
      );
      final rect = t.getRect(
        find.byKey(const ValueKey('primaryPlayPauseButton')),
      );
      loader.audio.complete();
      await tick(t);
      expect(current(c).isReady, isTrue);
      expect(current(c).timeline, isNull);
      expect(find.text('字幕檔下載中，請稍候…'), findsOneWidget);
      expect(
        t.getRect(find.byKey(const ValueKey('primaryPlayPauseButton'))),
        rect,
      );
      await t.tap(find.byKey(const ValueKey('primaryPlayPauseButton')));
      await tick(t);
      audio.advanceTo(2300);
      await tick(t);
      loader.subtitles.complete();
      await tick(t);
      expect(current(c).timeline, isNotNull);
      expect(find.text('Local or downloaded subtitle.'), findsOneWidget);
      expect(audio.snapshot.positionMs, 2300);
      expect(audio.snapshot.playing, isTrue);
      expect(audio.playCalls, 1);
      expect(audio.seekCalls, 0);
      expect(loader.opens, 1);
      await finish(t);
    },
  );
  testWidgets('subtitle failure has local retry while audio stays ready', (
    t,
  ) async {
    final c = await mount(t, cached: false, width: 320, height: 600);
    loader.audio.complete();
    await tick(t);
    loader.subtitles.completeError(StateError('fixture offline'));
    await tick(t);
    expect(current(c).isReady, isTrue);
    expect(find.text('字幕載入失敗'), findsOneWidget);
    expect(playButton(t).onPressed, isNotNull);
    loader.subtitles = Completer<void>();
    await t.tap(find.text('重試字幕'));
    await tick(t);
    expect(find.text('字幕檔下載中，請稍候…'), findsOneWidget);
    loader.subtitles.complete();
    await tick(t);
    expect(loader.opens, 1);
    expect(loader.subtitleCalls, 2);
    expect(current(c).timeline, isNotNull);
    await finish(t);
  });
  testWidgets(
    'audio failure retains verified reading and audio retry recovers',
    (t) async {
      final c = await mount(t, cached: true);
      loader.subtitles.complete();
      await tick(t);
      loader.audio.completeError(StateError('fixture unavailable'));
      await tick(t);
      expect(current(c).status, PlayerLoadStatus.error);
      expect(find.text('Local or downloaded subtitle.'), findsOneWidget);
      expect(find.byTooltip('重試音訊'), findsOneWidget);
      loader.audio = Completer<void>();
      await t.tap(find.byTooltip('重試音訊'));
      await tick(t);
      loader.audio.complete();
      await tick(t);
      await finish(t);
      expect(current(c).isReady, isTrue);
      expect(loader.opens, 2);
    },
  );
  testWidgets(
    'resume merge is completed before ready, with early local subtitle',
    (t) async {
      final c = await mount(t, cached: true, progressPending: true);
      loader.audio.complete();
      await tick(t);
      expect(current(c).isLoading, isTrue);
      expect(current(c).timeline, isNotNull);
      progress.localPositions[_material.id] = LocalPlaybackPosition(
        materialId: _material.id,
        positionMs: 2300,
        lastPlayedAtMs: 1,
      );
      loader.progress.complete();
      await tick(t);
      expect(current(c).isReady, isTrue);
      expect(audio.snapshot.positionMs, 2300);
      loader.subtitles.complete();
      await finish(t);
    },
  );
  testWidgets(
    'cloud resume timeout uses local position; late response never seeks',
    (t) async {
      final c = await mount(t, cached: true, progressPending: true);
      progress.localPositions[_material.id] = LocalPlaybackPosition(
        materialId: _material.id,
        positionMs: 2300,
        lastPlayedAtMs: 1,
      );
      loader.audio.complete();
      await tick(t);
      expect(current(c).isLoading, isTrue);
      await t.pump(const Duration(seconds: 2));
      await tick(t);
      expect(current(c).isReady, isTrue);
      expect(audio.snapshot.positionMs, 2300);
      progress.localPositions[_material.id] = LocalPlaybackPosition(
        materialId: _material.id,
        positionMs: 5000,
        lastPlayedAtMs: 2,
      );
      loader.progress.complete();
      loader.subtitles.complete();
      await finish(t);
      expect(audio.snapshot.positionMs, 2300);
    },
  );

  for (final early in [true, false]) {
    testWidgets(
      'local source survives ${early ? "early" : "late"} consent rejection',
      (t) async {
        final c = await mount(t, cached: true, progressPending: true);
        loader.localSource = true;
        const denied = SyncFailure(
          SyncFailureKind.permissionDenied,
          'consent_required',
        );
        if (early) {
          loader.progress.completeError(denied);
          await tick(t);
        }
        loader.audio.complete();
        loader.subtitles.completeError(denied);
        await tick(t);
        if (!early) {
          await t.pump(const Duration(seconds: 2));
          await tick(t);
          loader.progress.completeError(denied);
        }
        loader.learning.completeError(denied);
        await tick(t);
        expect(current(c).isReady, isTrue);
        expect(current(c).timeline, isNotNull);
        expect(find.text('Local or downloaded subtitle.'), findsOneWidget);
        await c.read(playerViewModelProvider.notifier).onCloudSyncDisabled();
        await t.tap(find.byKey(const ValueKey('primaryPlayPauseButton')));
        await tick(t);
        expect(audio.snapshot.materialId, _material.id);
        expect(audio.snapshot.playing, isTrue);
        expect(t.takeException(), isNull);
        await finish(t);
      },
    );
  }

  testWidgets('disabling sync unloads active remote source', (t) async {
    final c = await mount(t, cached: true);
    loader.audio.complete();
    loader.subtitles.complete();
    await finish(t);
    expect(current(c).isReady, isTrue);
    final stop = c.read(playerViewModelProvider.notifier).onCloudSyncDisabled();
    await tick(t);
    expect(audio.snapshot.materialId, isNull);
    await t.pumpWidget(const SizedBox.shrink());
    await tick(t);
    unawaited(stop);
  });

  testWidgets('late consent rejection revokes timed-out playback generation', (
    t,
  ) async {
    final c = await mount(t, cached: true, progressPending: true);
    loader.audio.complete();
    await tick(t);
    await t.pump(const Duration(seconds: 2));
    await tick(t);
    expect(current(c).isReady, isTrue);
    loader.progress.completeError(
      const SyncFailure(SyncFailureKind.permissionDenied, 'consent_required'),
    );
    await tick(t);
    expect(current(c).status, PlayerLoadStatus.error);
    expect(audio.snapshot.materialId, isNull);
    loader.subtitles.complete();
    await finish(t);
  });

  testWidgets(
    'source deadline retains subtitles and releases late source before retry',
    (t) async {
      final c = await mount(
        t,
        cached: true,
        sourceBudget: const Duration(milliseconds: 500),
      );
      final oldSource = loader.audio;
      await t.pump(const Duration(seconds: 1));
      await tick(t);
      expect(current(c).status, PlayerLoadStatus.error);
      expect(current(c).timeline, isNotNull);
      expect(loader.released, 0);
      loader.audio = Completer<void>()..complete();
      await t.tap(find.byTooltip('重試音訊'));
      await tick(t);
      expect(current(c).isReady, isTrue);
      oldSource.complete();
      await tick(t);
      expect(loader.released, 1);
      expect(audio.snapshot.materialId, _material.id);
      loader.subtitles.complete();
      await finish(t);
    },
  );

  testWidgets(
    'slow system media and failed bookmark initialization do not block audio',
    (t) async {
      final media = Completer<AudioMediaSessionPort>();
      final bookmarks = Completer<BookmarkRepository>();
      final c = await mount(
        t,
        cached: true,
        mediaPending: media,
        bookmarksPending: bookmarks,
      );
      loader.audio.complete();
      await tick(t);
      expect(current(c).isReady, isTrue);
      expect(current(c).bookmarkPhase, BookmarkLoadPhase.loading);
      expect(playButton(t).onPressed, isNotNull);
      bookmarks.completeError(StateError('fixture unavailable'));
      media.complete(FakeAudioMediaSession());
      await tick(t);
      expect(current(c).isReady, isTrue);
      expect(current(c).bookmarkPhase, BookmarkLoadPhase.failed);
      loader.subtitles.complete();
      await finish(t);
    },
  );

  testWidgets('30 rapid material opens keep only the latest generation', (
    t,
  ) async {
    final c = await mount(t, cached: false);
    final vm = c.read(playerViewModelProvider.notifier);
    final opens = <Future<void>>[];
    for (var i = 1; i <= 30; i++) {
      final material = LearningMaterial(
        id: 'lesson-$i',
        ownerId: _material.ownerId,
        title: 'Fixture $i',
        audioAssetId: 'audio-$i',
        status: MaterialStatus.cloudReady,
        createdAt: _material.createdAt,
        hasOfflineAudio: false,
        durationMs: 60000,
      );
      opens.add(vm.open(material));
      await tick(t);
    }
    expect(current(c).material?.id, 'lesson-30');
    loader.audio.complete();
    loader.subtitles.complete();
    loader.learning.complete();
    await tick(t);
    await Future.wait(opens);
    expect(current(c).isReady, isTrue);
    expect(current(c).material?.id, 'lesson-30');
    expect(audio.snapshot.materialId, 'lesson-30');
    expect(loader.released, loader.opens - 1);
    await t.pumpWidget(const SizedBox.shrink());
    await tick(t);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'switching account prevents late source, subtitle and learning publication',
    (t) async {
      final c = await mount(t, cached: true);
      expect(current(c).timeline, isNotNull);
      c.read(_scope.notifier).switchAccount();
      await tick(t);
      expect(current(c).material, isNull);
      loader.audio.complete();
      loader.subtitles.complete();
      await tick(t);
      expect(current(c).material, isNull);
      expect(audio.snapshot.materialId, isNull);
      expect(find.text('Local or downloaded subtitle.'), findsNothing);
      expect(loader.learningCalls, 0);
      await t.pumpWidget(const SizedBox.shrink());
      await tick(t);
    },
  );
}

Future<void> tick(WidgetTester t) async {
  for (var i = 0; i < 8; i++) {
    await t.pump(const Duration(milliseconds: 20));
  }
}

import 'package:english_learning_player/features/library/widgets/library_prewarm_binding.dart';
import 'package:english_learning_player/features/player/services/playback_prewarm_coordinator.dart';

import 'package:english_learning_player/features/library/domain/material_repository.dart';
import 'package:english_learning_player/features/library/widgets/library_material_list.dart';
import 'package:english_learning_player/features/library/widgets/library_item_menu.dart';
import 'package:english_learning_player/features/library/widgets/library_subtitle_grouping_menu.dart';
import 'package:english_learning_player/core/design_system/editorial_theme.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  final withSubtitle = LearningMaterial(
    id: 'with-subtitle',
    ownerId: 'test',
    title: '有字幕教材',
    audioAssetId: 'asset-1',
    status: MaterialStatus.localReady,
    createdAt: DateTime.utc(2026, 11, 10),
    downloadedAt: DateTime.utc(2026, 11, 10),
    durationMs: 1_096_000,
    byteLength: 45_508_710,
    subtitleTracks: const [
      MaterialSubtitleTrackSummary(
        languageTag: 'en',
        sourceName: 'lesson.en.srt',
        isSelected: true,
      ),
      MaterialSubtitleTrackSummary(
        languageTag: 'zh-TW',
        sourceName: 'lesson.zh-TW.srt',
        isSelected: true,
      ),
    ],
  );
  final withoutSubtitle = LearningMaterial(
    id: 'without-subtitle',
    ownerId: 'test',
    title: '無字幕教材',
    audioAssetId: 'asset-2',
    status: MaterialStatus.localReady,
    createdAt: DateTime.utc(2026),
  );

  testWidgets(
    'prewarm uses visible rows, recent material and cancels on background',
    (tester) async {
      tester.view.physicalSize = const Size(390, 500);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final materials = List.generate(
        30,
        (i) => LearningMaterial(
          id: 'cloud-$i',
          ownerId: 'test',
          title: 'Lesson $i',
          audioAssetId: 'audio-$i',
          status: MaterialStatus.cloudReady,
          createdAt: DateTime.utc(2026),
          hasOfflineAudio: false,
          byteLength: 1000000,
          durationMs: 60000,
        ),
      );
      final seen = <String>[];
      final coordinator = PlaybackPrewarmCoordinator(
        isAllowed: () => true,
        prepare: (m, token, reserve) async {
          seen.add(m.id);
          return 0;
        },
      );
      addTearDown(coordinator.dispose);
      var opens = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LibraryMaterialList(
              prewarmBinding: LibraryPrewarmBinding(
                coordinator: coordinator,
                recent: materials.last,
                playerBusy: false,
              ),
              library: AsyncData(materials),
              materials: materials,
              gridMode: false,
              onRetry: () {},
              onOpen: (_) => opens++,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(seen.first, 'cloud-29');
      expect(seen, ['cloud-29', 'cloud-0']);
      await tester.drag(find.byType(ListView), const Offset(0, -700));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 500));
      expect(seen.length, greaterThan(2));
      expect(seen.skip(2).every((id) => id != 'cloud-29'), isTrue);
      final before = seen.length;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 1));
      expect(seen.length, before);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
      expect(tester.takeException(), isNull);
      expect(opens, 0);
    },
  );

  testWidgets('shows concise date, duration, size and track counts', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: EditorialTheme.light,
          home: Scaffold(
            body: LibraryMaterialList(
              library: AsyncData([withSubtitle]),
              materials: [withSubtitle],
              gridMode: false,
              onRetry: () {},
              onOpen: (_) {},
            ),
          ),
        ),
      ),
    );

    expect(find.text('2026-11-10 · 18:16'), findsOneWidget);
    expect(find.text('43.4 MB · 字幕 2 · 音軌 1'), findsOneWidget);
    expect(find.textContaining('尚無字幕'), findsNothing);
  });

  testWidgets(
    'cloud catalog rows stream on tap and download through the menu',
    (tester) async {
      final cloud = LearningMaterial(
        id: 'cloud-only',
        ownerId: 'test',
        title: '雲端教材',
        audioAssetId: 'cloud-asset',
        status: MaterialStatus.cloudReady,
        createdAt: DateTime.utc(2026),
        hasOfflineAudio: false,
      );
      final actions = <LibraryItemAction>[];
      var opens = 0;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: EditorialTheme.light,
            home: Scaffold(
              body: LibraryMaterialList(
                library: AsyncData([cloud]),
                materials: [cloud],
                gridMode: false,
                onRetry: () {},
                onOpen: (_) => opens++,
                onMaterialAction: (_, action) => actions.add(action),
              ),
            ),
          ),
        ),
      );
      expect(find.text('字幕 0 · 音軌 1'), findsOneWidget);
      expect(find.text('尚未下載'), findsOneWidget);
      expect(find.textContaining('尚無字幕'), findsNothing);
      expect(find.textContaining('可串流'), findsNothing);
      await tester.tap(find.text('雲端教材'));
      expect(opens, 1);
      expect(actions, isEmpty);
      await tester.tap(find.byTooltip('更多選項'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('下載供離線播放'));
      expect(actions, [LibraryItemAction.downloadOffline]);
    },
  );

  testWidgets('groups materials with and without subtitles', (tester) async {
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: EditorialTheme.dark,
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: Scaffold(
              body: LibraryMaterialList(
                library: AsyncData([withSubtitle, withoutSubtitle]),
                materials: [withSubtitle, withoutSubtitle],
                gridMode: true,
                groupBySubtitles: true,
                onRetry: () {},
                onOpen: (_) {},
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.text('有字幕 · 1'), findsOneWidget);
    expect(find.text('無字幕 · 1'), findsOneWidget);
    expect(find.text('有字幕教材'), findsOneWidget);
    expect(find.text('無字幕教材'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('subtitle grouping menu selects grouped mode', (tester) async {
    var grouped = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: EditorialTheme.light,
        home: Scaffold(
          appBar: AppBar(
            actions: [
              LibrarySubtitleGroupingMenu(
                grouped: grouped,
                onChanged: (value) => grouped = value,
              ),
            ],
          ),
        ),
      ),
    );

    await tester.tap(find.byTooltip('字幕分類'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('依字幕分類'), warnIfMissed: false);
    expect(grouped, isTrue);
  });
}

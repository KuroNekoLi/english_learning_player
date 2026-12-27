import 'package:english_learning_player/core/design_system/editorial_theme.dart';
import 'package:english_learning_player/features/library/domain/material_repository.dart';
import 'package:english_learning_player/features/player/playback_history_provider.dart';
import 'package:english_learning_player/features/player/widgets/playback_history_page.dart';
import 'package:english_learning_player/features/progress/domain/progress_models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('history confirms both single and multiple deletion', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final entries = [
      for (final id in ['A', 'B', 'C'])
        PlaybackHistoryEntry(
          material: LearningMaterial(
            id: id,
            ownerId: 'test',
            title: 'Lesson $id',
            audioAssetId: id,
            status: MaterialStatus.localReady,
            createdAt: DateTime.utc(2026),
          ),
          position: LocalPlaybackPosition(
            materialId: id,
            positionMs: 5000,
            lastPlayedAtMs: 1795752000000,
          ),
        ),
    ];
    final removed = <Set<String>>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          playbackHistoryProvider.overrideWith(
            (ref) async => [
              for (final e in entries)
                if (!removed.any((ids) => ids.contains(e.material.id))) e,
            ],
          ),
          removePlaybackHistoryProvider.overrideWith(
            (ref) => (_, ids) async {
              removed.add(Set.of(ids));
              ref.invalidate(playbackHistoryProvider);
            },
          ),
        ],
        child: MaterialApp(
          theme: EditorialTheme.dark,
          home: const PlaybackHistoryPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('播放紀錄選項').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('刪除紀錄'));
    await tester.pumpAndSettle();
    expect(find.text('刪除 1 筆播放紀錄？'), findsOneWidget);
    await tester.tap(find.text('刪除'));
    await tester.pumpAndSettle();
    expect(removed, [
      {'A'},
    ]);

    await tester.tap(find.text('多選'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Lesson B'));
    await tester.tap(find.text('Lesson C'));
    await tester.pumpAndSettle();
    expect(find.text('已選 2 筆'), findsOneWidget);
    await tester.tap(find.byTooltip('刪除所選紀錄'));
    await tester.pumpAndSettle();
    expect(find.text('刪除 2 筆播放紀錄？'), findsOneWidget);
    await tester.tap(find.text('刪除'));
    await tester.pumpAndSettle();
    expect(removed, [
      {'A'},
      {'B', 'C'},
    ]);
    expect(find.text('尚無播放紀錄'), findsOneWidget);
  });

  testWidgets('tapping a history row calls the play action for that material', (
    tester,
  ) async {
    final material = LearningMaterial(
      id: 'lesson',
      ownerId: 'test',
      title: 'History lesson',
      audioAssetId: 'asset',
      status: MaterialStatus.localReady,
      createdAt: DateTime.utc(2026),
    );
    final entry = PlaybackHistoryEntry(
      material: material,
      position: const LocalPlaybackPosition(
        materialId: 'lesson',
        positionMs: 125000,
        lastPlayedAtMs: 1795752000000,
      ),
    );
    PlaybackHistoryEntry? selected;

    await tester.pumpWidget(
      MaterialApp(
        theme: EditorialTheme.light,
        home: Scaffold(
          body: PlaybackHistoryList(
            entries: [entry],
            onPlay: (value) => selected = value,
          ),
        ),
      ),
    );

    expect(find.text('History lesson'), findsOneWidget);
    expect(find.textContaining('上次位置 02:05'), findsOneWidget);
    await tester.tap(find.text('History lesson'));

    expect(selected?.material.id, 'lesson');
    expect(selected?.position.positionMs, 125000);
  });
}

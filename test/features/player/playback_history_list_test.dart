import 'package:english_learning_player/core/design_system/editorial_theme.dart';
import 'package:english_learning_player/features/library/material_repository.dart';
import 'package:english_learning_player/features/player/playback_history_provider.dart';
import 'package:english_learning_player/features/player/widgets/playback_history_page.dart';
import 'package:english_learning_player/features/progress/domain/progress_models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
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

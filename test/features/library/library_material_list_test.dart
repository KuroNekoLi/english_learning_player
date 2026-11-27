import 'package:english_learning_player/features/library/material_repository.dart';
import 'package:english_learning_player/features/library/widgets/library_material_list.dart';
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
    createdAt: DateTime.utc(2026),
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

  testWidgets('shows track languages and status directly in the library', (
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

    expect(find.textContaining('English · lesson.en.srt'), findsOneWidget);
    expect(find.textContaining('中文（繁體） · lesson.zh-TW.srt'), findsOneWidget);
    expect(find.textContaining('已下載，可離線播放'), findsOneWidget);
  });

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

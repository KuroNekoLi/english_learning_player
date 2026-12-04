import 'package:english_learning_player/core/design_system/editorial_theme.dart';
import 'package:english_learning_player/core/design_system/editorial_tokens.dart';
import 'package:english_learning_player/features/learning/domain/learning_session.dart';
import 'package:english_learning_player/features/player/widgets/subtitle_cue_card.dart';
import 'package:english_learning_player/features/player/widgets/subtitle_transcript.dart';
import 'package:english_learning_player/features/player/subtitle_follow_controller.dart';
import 'package:english_learning_player/features/subtitles/domain/subtitle_models.dart';
import 'package:english_learning_player/features/subtitles/domain/subtitle_timeline.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

SubtitleTimeline timeline(int count) {
  SubtitleTrack track(String language, bool english) => SubtitleTrack(
    id: language,
    ownerId: 'owner',
    materialId: 'lesson',
    languageTag: language,
    sourceName: 'fixture.srt',
    originalBytes: const [],
    revision: 1,
    offsetMs: 0,
    selectionMode: SubtitleSelectionMode.automatic,
    isSelected: true,
    cues: [
      for (var i = 0; i < count; i++)
        SubtitleCue(
          id: '$language-$i',
          sequence: i + 1,
          startMs: i * 1000,
          endMs: i * 1000 + 900,
          text: english
              ? 'Sentence $i. ${List.filled(i % 7, 'More words for variable heights.').join(' ')}'
              : '第 $i 句。 ${List.filled(i % 5, '測試不同字幕長度。').join()}',
        ),
    ],
  );
  return SubtitleTimeline(track('en', true), track('zh', false));
}

Finder card(int index) => find.byWidgetPredicate(
  (w) => w is SubtitleCueCard && w.line.cue.id == 'en-$index',
);
Finder activeCard() =>
    find.byWidgetPredicate((w) => w is SubtitleCueCard && w.active);
final viewport = find.byKey(const ValueKey('subtitleTranscriptList'));

Future<void> mount(
  WidgetTester tester,
  SubtitleTimeline data,
  ValueNotifier<int?> active, {
  bool dark = false,
  ValueNotifier<bool>? suspended,
  SubtitleFollowController? controller,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 780);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final followController = controller ?? SubtitleFollowController();
  if (controller == null) addTearDown(followController.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: dark ? EditorialTheme.dark : EditorialTheme.light,
      home: Scaffold(
        body: ValueListenableBuilder<int?>(
          valueListenable: active,
          builder: (context, index, _) => ListenableBuilder(
            listenable: suspended ?? active,
            builder: (context, _) => SubtitleTranscript(
              followSuspended: suspended?.value ?? false,
              followController: followController,
              timeline: data,
              materialId: 'lesson',
              materialTitle: 'Fixture',
              visibility: SubtitleVisibility.bilingual,
              activeCueId: index == null ? null : 'en-$index',
              intensive: false,
              isCurrentCueBookmarked: false,
              onPlayCue: (_) async {},
              onBookmark: () async {},
              playing: true,
              onTogglePlayback: () async {},
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void expectActive(WidgetTester tester, int index) {
  expect(activeCard(), findsOneWidget);
  expect(tester.widget<SubtitleCueCard>(activeCard()).line.cue.id, 'en-$index');
  expect(tester.widget<SubtitleCueCard>(activeCard()).playing, isTrue);
  final material = find
      .descendant(of: card(index), matching: find.byType(Material))
      .first;
  expect(tester.widget<Material>(material).animationDuration, Duration.zero);
  final activeColor = EditorialColors.of(tester.element(card(index)))
      .activeSubtitle;
  expect(tester.widget<Material>(material).color, activeColor);
  // Verify the actual Material shape, not only the target color property.
  final shape = find
      .descendant(of: material, matching: find.byType(PhysicalShape))
      .first;
  expect(tester.widget<PhysicalShape>(shape).color, activeColor);
  expect(
    find.descendant(
      of: card(index),
      matching: find.byIcon(Icons.pause_rounded),
    ),
    findsOneWidget,
  );
  expect(
    tester.getRect(viewport).overlaps(tester.getRect(card(index))),
    isTrue,
  );
}

void main() {
  for (final target in [100, 500, 1000]) {
    testWidgets('unbuilt cue $target is active on its first visible frame', (
      tester,
    ) async {
      final active = ValueNotifier<int?>(0);
      addTearDown(active.dispose);
      await mount(tester, timeline(1002), active, dark: target == 500);
      expect(card(target), findsNothing);
      active.value = target;
      // No pumpAndSettle: catch the first frame containing the actual target.
      var appeared = false;
      for (var frame = 0; frame < 4; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        if (card(target).evaluate().isNotEmpty &&
            tester.getRect(viewport).overlaps(tester.getRect(card(target)))) {
          expectActive(tester, target);
          appeared = true;
          break;
        }
      }
      expect(appeared, isTrue);
      await tester.pumpAndSettle();
      expectActive(tester, target);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('manual scroll keeps browsing; return follows latest exact cue', (
    tester,
  ) async {
    final active = ValueNotifier<int?>(0);
    addTearDown(active.dispose);
    await mount(tester, timeline(1002), active);
    await tester.drag(viewport, const Offset(0, -300));
    await tester.pumpAndSettle();
    active.value = 100;
    await tester.pumpAndSettle();
    expect(card(100), findsNothing);
    expect(find.text('回到播放位置'), findsOneWidget);
    await tester.tap(find.text('回到播放位置'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expectActive(tester, 100);
    await tester.pumpAndSettle();
    expect(find.text('回到播放位置'), findsNothing);
    // The sliver before the anchor supports ordinary backward browsing.
    await tester.drag(viewport, const Offset(0, 380));
    await tester.pumpAndSettle();
    expect(card(99), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'WP-32.6.3 suspending follow freezes viewport across distant changes and resumes latest cue',
    (tester) async {
      final active = ValueNotifier<int?>(0);
      final suspended = ValueNotifier(false);
      addTearDown(active.dispose);
      addTearDown(suspended.dispose);
      await mount(tester, timeline(1002), active, suspended: suspended);
      final controller = tester.widget<CustomScrollView>(viewport).controller!;
      final before = controller.offset;
      suspended.value = true;
      await tester.pumpAndSettle();
      active.value = 100;
      await tester.pumpAndSettle();
      active.value = 500;
      await tester.pumpAndSettle();
      expect(card(500), findsNothing);
      expect(controller.offset, before);
      suspended.value = false;
      await tester.pumpAndSettle();
      expectActive(tester, 500);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'WP-32.6.3 preserves manually disabled follow after overlay closes',
    (tester) async {
      final active = ValueNotifier<int?>(0);
      final suspended = ValueNotifier(false);
      addTearDown(active.dispose);
      addTearDown(suspended.dispose);
      await mount(tester, timeline(1002), active, suspended: suspended);
      await tester.drag(viewport, const Offset(0, -300));
      await tester.pumpAndSettle();
      final controller = tester.widget<CustomScrollView>(viewport).controller!;
      final before = controller.offset;
      suspended.value = true;
      await tester.pumpAndSettle();
      active.value = 1000;
      await tester.pumpAndSettle();
      suspended.value = false;
      await tester.pumpAndSettle();
      expect(card(1000), findsNothing);
      expect(controller.offset, before);
      expect(find.text('回到播放位置'), findsOneWidget);
      await tester.tap(find.text('回到播放位置'));
      await tester.pumpAndSettle();
      expectActive(tester, 1000);
    },
  );

  testWidgets('rapid distant changes and backward seek settle on latest cue', (
    tester,
  ) async {
    final active = ValueNotifier<int?>(0);
    addTearDown(active.dispose);
    await mount(tester, timeline(1002), active);
    active.value = 100;
    await tester.pump();
    active.value = 1000;
    await tester.pump();
    active.value = 500;
    await tester.pump();
    await tester.pumpAndSettle();
    expectActive(tester, 500);
    active.value = 0;
    await tester.pumpAndSettle();
    expectActive(tester, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('short animation is superseded by a distant seek', (
    tester,
  ) async {
    final active = ValueNotifier<int?>(100);
    addTearDown(active.dispose);
    await mount(tester, timeline(1002), active);
    active.value = 101;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    active.value = 1001;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expectActive(tester, 1001);
    await tester.pumpAndSettle();
    expectActive(tester, 1001);
    expect(tester.takeException(), isNull);
  });

  testWidgets('safe reading zone aligns a short cue inside the zone', (
    tester,
  ) async {
    final active = ValueNotifier<int?>(0);
    final controller = SubtitleFollowController();
    addTearDown(active.dispose);
    addTearDown(controller.dispose);
    await mount(tester, timeline(20), active, controller: controller);
    for (var cue = 1; cue <= 8; cue++) {
      active.value = cue;
      await tester.pumpAndSettle();
    }
    final viewportRect = tester.getRect(viewport);
    final cueRect = tester.getRect(card(8));
    expect(
      cueRect.top,
      greaterThanOrEqualTo(viewportRect.top + viewportRect.height * .2 - 1),
    );
    expect(
      cueRect.bottom,
      lessThanOrEqualTo(viewportRect.top + viewportRect.height * .6 + 1),
    );
  });

  testWidgets('safe reading zone reduces scroll requests on short cue runs', (
    tester,
  ) async {
    Future<(int, double)> measure(FollowScrollStrategy strategy) async {
      final active = ValueNotifier<int?>(0);
      final controller = SubtitleFollowController(scrollStrategy: strategy);
      addTearDown(active.dispose);
      addTearDown(controller.dispose);
      await mount(tester, timeline(1002), active, controller: controller);
      for (var cue = 1; cue <= 8; cue++) {
        active.value = cue;
        await tester.pumpAndSettle();
      }
      return (
        controller.automaticScrollCount,
        controller.estimatedScrollDistance,
      );
    }

    final fixed = await measure(FollowScrollStrategy.fixedAnchor);
    await tester.pumpWidget(const SizedBox.shrink());
    final safe = await measure(FollowScrollStrategy.safeReadingZone);
    expect(safe.$1, lessThan(fixed.$1));
    expect(safe.$2, lessThan(fixed.$2));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'adjacent highlighter changes immediately without row height or identity change',
    (tester) async {
      final active = ValueNotifier<int?>(0);
      addTearDown(active.dispose);
      await mount(tester, timeline(20), active);
      final oldHeight = tester.getSize(card(0)).height;
      final newHeight = tester.getSize(card(1)).height;
      final ink = find
          .descendant(of: card(1), matching: find.byType(InkWell))
          .first;
      final element = tester.element(ink);
      active.value = 1;
      await tester.pump();
      expectActive(tester, 1);
      expect(tester.getSize(card(0)).height, oldHeight);
      expect(tester.getSize(card(1)).height, newHeight);
      expect(tester.element(ink), same(element));
      expect(find.byTooltip('收藏本句'), findsOneWidget);
      await tester.pumpAndSettle();
      expectActive(tester, 1);
    },
  );
}

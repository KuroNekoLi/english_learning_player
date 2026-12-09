import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../../tool/adaptive_app_shell_preview.dart';

const capture = bool.fromEnvironment('ELP_WP35_CAPTURE');
const firstTitle = 'How artificial intelligence is changing the way we work';
Future<void> setup(WidgetTester t, Size size, {double scale = 1}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = size;
  t.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(t.view.resetDevicePixelRatio);
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  await t.runAsync(() async {
    for (final entry in {
      'Inter': 'assets/fonts/Inter.ttf',
      'Source Serif 4': 'assets/fonts/SourceSerif4.ttf',
      'Noto Sans TC': 'assets/fonts/NotoSansTC.ttf',
      'MaterialIcons': 'fonts/MaterialIcons-Regular.otf',
    }.entries) {
      await (FontLoader(
        entry.key,
      )..addFont(rootBundle.load(entry.value))).load();
    }
  });
  await t.pumpWidget(const AdaptivePreviewApp());
  await t.pumpAndSettle();
}

Future<void> tap(WidgetTester t, Finder f) async {
  final target = f.first;
  if (target.hitTestable().evaluate().isEmpty) await t.ensureVisible(target);
  await t.tap(target);
  await t.pumpAndSettle();
}

Future<void> shot(WidgetTester t, String name) async {
  if (capture) {
    await expectLater(
      find.byType(AdaptivePreviewShell),
      matchesGoldenFile('/tmp/elp-wp35-$name.png'),
    );
  }
}

void main() {
  WidgetController.hitTestWarningShouldBeFatal = true;
  testWidgets('mobile feed and instant local filters', (t) async {
    await setup(t, const Size(390, 844));
    expect(find.byKey(const Key('adaptive-bottom')), findsOneWidget);
    expect(find.text('找到 3 部教材'), findsOneWidget);
    await shot(t, 'mobile-feed');
    await tap(t, find.text('近七天'));
    expect(find.text('找到 8 部教材'), findsOneWidget);
    await tap(t, find.byTooltip('搜尋教材'));
    await t.enterText(find.byType(TextField), 'Arctic');
    await t.pumpAndSettle();
    expect(find.text('找到 1 部教材'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'notfound');
    await t.pumpAndSettle();
    FocusManager.instance.primaryFocus?.unfocus();
    final scroll = t.widget<CustomScrollView>(find.byType(CustomScrollView));
    scroll.controller!.jumpTo(scroll.controller!.position.maxScrollExtent);
    await t.pumpAndSettle();
    await tap(t, find.text('改查近七天'));
    expect(find.text('找到 8 部教材'), findsOneWidget);
    await tap(t, find.text('來源 · 全部 4 個'));
    await tap(t, find.text('全部來源'));
    await tap(t, find.text('CNN'));
    expect(find.text('找到 2 部教材'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
  testWidgets(
    'navigation and resize retain filter, playback position and active lesson',
    (t) async {
      await setup(t, const Size(390, 844));
      await tap(t, find.text('近七天'));
      await tap(t, find.byTooltip('繼續學習'));
      expect(find.text('逐句字幕'), findsOneWidget);
      expect(find.text('4:12'), findsOneWidget);
      await shot(t, 'mobile-player');
      await tap(t, find.byTooltip('下一句'));
      expect(find.text('4:24'), findsOneWidget);
      await tap(t, find.byTooltip('返回並保留播放'));
      expect(find.text('4:24 / 10:51 · 模擬播放'), findsOneWidget);
      await tap(t, find.text('單字庫'));
      expect(find.text('我的單字庫'), findsOneWidget);
      await tap(t, find.byTooltip('暫停迷你播放器'));
      expect(find.byTooltip('播放迷你播放器'), findsOneWidget);
      await shot(t, 'mobile-mini');
      t.view.physicalSize = const Size(1280, 800);
      await t.pumpAndSettle();
      expect(find.byKey(const Key('adaptive-rail')), findsOneWidget);
      expect(
        t.widget<NavigationRail>(find.byType(NavigationRail)).extended,
        isTrue,
      );
      await tap(t, find.text('雲端教材'));
      expect(find.text('找到 8 部教材'), findsOneWidget);
      await shot(t, 'desktop-feed');
      await tap(t, find.byTooltip('展開播放器'));
      expect(find.text('4:24'), findsOneWidget);
      expect(find.byTooltip('開始播放'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets('offline failure and retry, dark mode and desktop rail', (
    t,
  ) async {
    await setup(t, const Size(800, 900));
    expect(
      t.widget<NavigationRail>(find.byType(NavigationRail)).extended,
      isFalse,
    );
    await tap(t, find.text('設定'));
    await tap(t, find.text('深色模式'));
    await tap(t, find.text('模擬離線'));
    await tap(t, find.text('雲端教材'));
    await tap(t, find.byTooltip('重新整理索引'));
    expect(find.text('索引更新失敗，保留上次資料'), findsOneWidget);
    await shot(t, 'tablet-dark-offline');
    await tap(t, find.byTooltip('離線下載').first);
    expect(find.text('下載失敗 · 重試'), findsOneWidget);
    await tap(t, find.text('設定'));
    await tap(t, find.text('模擬離線'));
    await tap(t, find.text('雲端教材'));
    await tap(t, find.byTooltip('重試下載'));
    expect(find.text('離線完整'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
  testWidgets('320 logical px and 200 percent text remain operable', (t) async {
    await setup(t, const Size(320, 720), scale: 2);
    expect(find.byKey(const Key('adaptive-bottom')), findsOneWidget);
    await shot(t, 'mobile-large-text');
    await tap(t, find.text('設定'));
    expect(find.text('深色模式'), findsOneWidget);
    await tap(t, find.text('雲端教材'));
    expect(find.text('今天學點什麼？'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
  testWidgets(
    'wide desktop transcript fills viewport; focus and split preserve session',
    (t) async {
      await setup(t, const Size(1600, 900));
      await tap(t, find.byTooltip('開始學習 $firstTitle'));
      final transcript = find.byKey(const Key('workspace-transcript'));
      final transport = find.byKey(const Key('workspace-transport'));
      expect(t.getSize(transcript).width, 1552);
      expect(t.getSize(transport).height, lessThan(120));
      await shot(t, 'desktop-player-wide');
      await tap(t, find.byTooltip('專注閱讀'));
      expect(t.getSize(transcript).width, 900);
      await tap(t, find.byTooltip('寬版閱讀'));
      expect(t.getSize(transcript).width, 1552);
      await tap(t, find.byTooltip('雙欄學習'));
      expect(find.byKey(const Key('workspace-study')), findsOneWidget);
      expect(find.text('change the way'), findsOneWidget);
      await shot(t, 'desktop-player-split');
      await tap(t, find.byTooltip('播放本句 0:12'));
      expect(find.text('make room for'), findsOneWidget);
      expect(find.text('目前句 · 0:12'), findsOneWidget);
      await tap(t, find.text('文法解析'));
      expect(find.text('need to + V'), findsOneWidget);
      await shot(t, 'desktop-player-grammar');
      t.view.physicalSize = const Size(1024, 768);
      await t.pumpAndSettle();
      expect(find.byTooltip('雙欄學習'), findsNothing);
      expect(find.byKey(const Key('workspace-transcript')), findsNothing);
      t.view.physicalSize = const Size(1600, 900);
      await t.pumpAndSettle();
      expect(find.byKey(const Key('workspace-transcript')), findsOneWidget);
      expect(find.text('need to + V'), findsOneWidget);
      await tap(t, find.byTooltip('單欄學習'));
      expect(t.getSize(transcript).width, 1552);
      expect(
        find.descendant(of: transport, matching: find.text('0:12')),
        findsOneWidget,
      );
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'mobile player does not force split; controls fit at 200 percent text',
    (t) async {
      await setup(t, const Size(320, 720), scale: 2);
      await tap(t, find.byTooltip('繼續學習'));
      expect(find.byTooltip('雙欄學習'), findsNothing);
      expect(find.byKey(const Key('workspace-transcript')), findsOneWidget);
      expect(t.takeException(), isNull);
      await tap(t, find.byTooltip('下一句'));
      expect(
        find.descendant(
          of: find.byKey(const Key('workspace-transport')),
          matching: find.text('4:24'),
        ),
        findsOneWidget,
      );
      expect(t.takeException(), isNull);
    },
  );
}

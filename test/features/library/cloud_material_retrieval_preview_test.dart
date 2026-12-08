import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show CustomScrollView;

import '../../../tool/cloud_material_retrieval_preview.dart';

const capture = bool.fromEnvironment('ELP_RETRIEVAL_CAPTURE');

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
  await t.pumpWidget(const RetrievalPreviewApp());
  await t.pumpAndSettle();
}

Future<void> tap(WidgetTester t, String label) async {
  final f = find.text(label).first;
  if (f.hitTestable().evaluate().isEmpty) {
    await t.ensureVisible(f);
  }
  await t.tap(f);
  await t.pumpAndSettle();
}

Future<void> shot(WidgetTester t, Type type, String name) async {
  if (capture) {
    await expectLater(
      find.byType(type),
      matchesGoldenFile('/tmp/elp-retrieval-$name.png'),
    );
  }
}

void main() {
  WidgetController.hitTestWarningShouldBeFatal = true;
  test('Taipei boundaries, unknown date exclusion, cloud only, descending', () {
    final today = taipeiDay(fixtureNow);
    expect(today, DateTime.utc(2026, 12, 9));
    final c = Criteria({'bbc'}, today, today);
    expect(c.apply(fixtures).map((m) => m.id), ['a', 'b', 'c', 'd']);
    final yesterday = today.subtract(const Duration(days: 1));
    expect(
      Criteria({'bbc'}, yesterday, yesterday).apply(fixtures).map((m) => m.id),
      ['old'],
    );
    expect(
      Criteria(
        {'bbc'},
        today.subtract(const Duration(days: 6)),
        today,
      ).apply(fixtures).map((m) => m.id),
      ['a', 'b', 'c', 'd', 'old', 'older'],
    );
    expect(
      Criteria({'bbc', 'cnn'}, today, today).apply(fixtures).map((m) => m.id),
      ['a', 'b', 'c', 'd', 'g'],
    );
  });
  testWidgets(
    'mobile route stack preserves criteria and scroll on player back',
    (t) async {
      await setup(t, const Size(390, 844));
      await shot(t, LibraryPreview, 'mobile-library');
      await tap(t, '取得雲端教材');
      await shot(t, CriteriaPage, 'mobile-criteria');
      await tap(t, '查詢可用教材');
      expect(find.text('找到 4 部教材'), findsOneWidget);
      await shot(t, ResultsPage, 'mobile-results');
      final scroll = find.byType(CustomScrollView);
      await t.drag(scroll, const Offset(0, -330));
      await t.pumpAndSettle();
      final before = t.widget<CustomScrollView>(scroll).controller!.offset;
      expect(before, greaterThan(0));
      final f = find.text('繼續學習');
      if (f.hitTestable().evaluate().isEmpty) {
        await t.ensureVisible(f);
      }
      final position = t.widget<CustomScrollView>(scroll).controller!.offset;
      await t.tap(f);
      await t.pumpAndSettle();
      expect(find.text('播放器（導頁示意）'), findsOneWidget);
      await shot(t, PlayerPreview, 'mobile-player');
      await tap(t, '返回搜尋結果');
      expect(
        t.widget<CustomScrollView>(scroll).controller!.offset,
        closeTo(position, 1),
      );
      await t.drag(scroll, const Offset(0, 1500));
      await t.pumpAndSettle();
      await tap(t, '修改條件');

      expect(find.text('12/9（台灣日期）'), findsOneWidget);
      await tap(t, '昨日');
      await tap(t, '查詢可用教材');
      expect(find.text('找到 1 部教材'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'desktop multi-source, select all downloadable, complete without duplicates',
    (t) async {
      await setup(t, const Size(1280, 800));
      await tap(t, '取得雲端教材');
      await tap(t, '選擇全部');
      await shot(t, CriteriaPage, 'desktop-criteria');
      await tap(t, '查詢可用教材');
      expect(find.text('找到 7 部教材'), findsOneWidget);
      await shot(t, ResultsPage, 'desktop-results');
      await tap(t, '多選');
      await tap(t, '全選可下載');
      expect(find.text('下載所選 6 部教材'), findsOneWidget);
      await shot(t, ResultsPage, 'desktop-multi');
      await t.tap(find.text('下載所選 6 部教材'));
      await t.pump();
      for (var i = 0; i < 7; i++) {
        await t.pump(const Duration(milliseconds: 700));
      }
      await t.pumpAndSettle();
      final store = t.widget<ResultsPage>(find.byType(ResultsPage)).store;
      expect(
        store.transfers.values.where((v) => v == Transfer.complete).length,
        7,
      );
      await tap(t, '未完整下載');
      expect(find.text('沒有未完整下載的教材'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'stale, failure and absent catalog distinguish unavailable from empty',
    (t) async {
      await setup(t, const Size(390, 844));
      await t.tap(find.byTooltip('切換明暗主題'));
      await t.pumpAndSettle();
      await tap(t, '取得雲端教材');
      await tap(t, '查詢可用教材');
      final store = t.widget<ResultsPage>(find.byType(ResultsPage)).store;
      store.changeCatalog(CatalogState.stale);
      await t.pumpAndSettle();
      expect(find.text('顯示上次同步的教材，可能不是最新'), findsOneWidget);
      await shot(t, ResultsPage, 'mobile-dark-stale');
      store.changeCatalog(CatalogState.failed);
      await t.pumpAndSettle();
      expect(find.text('更新失敗，仍顯示上次同步的教材'), findsOneWidget);
      await t.tap(find.byTooltip('重新整理教材索引'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      await t.pumpAndSettle();
      expect(find.text('更新失敗，仍顯示上次同步的教材'), findsOneWidget);
      store.changeCatalog(CatalogState.unavailable);
      await t.pumpAndSettle();
      expect(find.text('尚未取得教材索引'), findsOneWidget);
      expect(find.text('找到 4 部教材'), findsNothing);
      await shot(t, ResultsPage, 'mobile-dark-unavailable');
      expect(t.takeException(), isNull);
    },
  );
  testWidgets('320px and 200 percent text do not overflow', (t) async {
    await setup(t, const Size(320, 600), scale: 2);
    await tap(t, '取得雲端教材');
    await tap(t, '查詢可用教材');
    expect(find.text('找到 4 部教材'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}

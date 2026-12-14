import 'package:english_learning_player/core/db/account_scope.dart';
import 'package:english_learning_player/core/design_system/editorial_theme.dart';
import 'package:english_learning_player/features/library/domain/cloud_material_criteria.dart';
import 'package:english_learning_player/features/library/widgets/cloud_material_feed_page.dart';
import 'package:english_learning_player/features/library/material_repository.dart';
import 'package:english_learning_player/features/player/recent_playback_provider.dart';
import 'package:english_learning_player/features/library/library_view_model.dart';
import 'package:english_learning_player/features/library/cloud_material_retrieval_view_model.dart';
import 'package:english_learning_player/features/library/services/offline_material_verifier.dart';
import 'package:english_learning_player/features/player/playback_history_provider.dart';
import 'package:english_learning_player/features/sync/firebase_sync_dependencies.dart';
import 'package:english_learning_player/core/db/account_database_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'cloud_material_retrieval_test.dart'
    show item, scope, testScope, bbc, cnn;

const capture = bool.fromEnvironment('ELP_WP35_FEED_CAPTURE');
Future<void> captureFeed(String name) async {
  if (capture) {
    await expectLater(
      find.byType(CloudMaterialFeedPage),
      matchesGoldenFile('/tmp/elp-wp35-phase3-$name.png'),
    );
  }
}

Future<void> mount(
  WidgetTester t,
  ProviderContainer c, {
  Size size = const Size(1280, 800),
  bool dark = false,
  double scale = 1,
  VoidCallback? onSignIn,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = size;
  t.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(t.view.resetDevicePixelRatio);
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  if (capture) {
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
  }
  await t.pumpWidget(
    UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        theme: dark ? EditorialTheme.dark : EditorialTheme.light,
        home: CloudMaterialFeedPage(
          scope: scope,
          onSignIn: onSignIn,
          openPlayer: (context, m) => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) =>
                  Scaffold(appBar: AppBar(title: Text('Player: ${m.id}'))),
            ),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
}

ProviderContainer fixture(
  List<LearningMaterial> items, {
  void Function()? onRead,
  void Function()? onCheck,
  RecentPlayback? recent,
}) {
  final c = ProviderContainer(
    overrides: [
      accountScopeProvider.overrideWith((ref) => ref.watch(testScope)),
      libraryViewModelProvider.overrideWith((ref) async {
        onRead?.call();
        return items;
      }),
      recentPlaybackProvider.overrideWith((ref) async => recent),
      playbackHistoryProvider.overrideWith((ref) async => []),
      firebaseSyncRuntimeProvider.overrideWith((ref) async => null),
      retrievalOfflineCheckProvider.overrideWithValue((_, id) async {
        onCheck?.call();
        return id == 'Cached report'
            ? OfflineMaterialReadiness.ready
            : OfflineMaterialReadiness.incomplete;
      }),
    ],
  );
  addTearDown(c.dispose);
  return c;
}

Future<void> tap(WidgetTester t, String label) async {
  final f = find.text(label).first;
  if (f.hitTestable().evaluate().isEmpty) {
    if (f.evaluate().isNotEmpty) {
      await t.ensureVisible(f);
    } else {
      await t.scrollUntilVisible(
        f,
        160,
        scrollable: find.byType(Scrollable).first,
      );
    }
  }
  await t.tap(f);
  await t.pumpAndSettle();
}

void main() {
  WidgetController.hitTestWarningShouldBeFatal = true;
  testWidgets('signed-out empty feed offers sign-in instead of cloud refresh', (
    t,
  ) async {
    var signIns = 0;
    final c = fixture([]);
    await mount(
      t,
      c,
      size: const Size(320, 700),
      scale: 1.3,
      onSignIn: () => signIns++,
    );
    expect(find.byTooltip('重新整理教材索引'), findsNothing);
    await tap(t, '前往登入');
    expect(signIns, 1);
    expect(find.text('登入後查看雲端教材'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
  test(
    'today includes both production canary publication timestamps in Taipei',
    () {
      final criteria = CloudMaterialCriteria.relative(
        {bbc, 'UCIALMKvObZNtJ6AmdCLP7Lg'},
        CloudMaterialPeriod.today,
        DateTime.utc(2026, 12, 10, 4, 52),
      );
      final materials = [
        item(
          'Bank of Canada canary',
          DateTime.utc(2026, 12, 9, 22),
          source: 'UCIALMKvObZNtJ6AmdCLP7Lg',
        ),
        item('Nvidia BBC canary', DateTime.utc(2026, 12, 10, 2), source: bbc),
        item('Previous Taipei day', DateTime.utc(2026, 12, 9, 15, 59)),
      ];
      expect(criteria.apply(materials, scope.ownerId).map((m) => m.title), [
        'Nvidia BBC canary',
        'Bank of Canada canary',
      ]);
    },
  );
  test('criteria equality canonicalizes source order', () {
    final now = DateTime.utc(2026, 12, 9, 1);
    final a = CloudMaterialCriteria.relative(
      {bbc, cnn},
      CloudMaterialPeriod.today,
      now,
    );
    final b = CloudMaterialCriteria.relative(
      {cnn, bbc},
      CloudMaterialPeriod.today,
      now,
    );
    expect(a, b);
    expect(a.hashCode, b.hashCode);
    expect(
      a,
      isNot(
        CloudMaterialCriteria.relative({bbc}, CloudMaterialPeriod.today, now),
      ),
    );
  });
  testWidgets(
    'real feed defaults all sources today; title filter stays local and keeps offline checks stable',
    (t) async {
      final start = taipeiCalendarDay(DateTime.now())
          .subtract(const Duration(hours: 8));
      var reads = 0, checks = 0;
      final c = fixture(
        [
          item(
            'CNN Artificial Intelligence',
            start.add(const Duration(minutes: 3)),
            source: cnn,
          ),
          item(
            'Cached report',
            start.add(const Duration(minutes: 2)),
            cached: true,
          ),
          item(
            'Partial report',
            start.add(const Duration(minutes: 1)),
            cached: true,
          ),
          item('Yesterday BBC', start.subtract(const Duration(minutes: 1))),
          item('Other private', start, owner: 'other'),
          item('No published date', null),
        ],
        onRead: () => reads++,
        onCheck: () => checks++,
      );
      await mount(t, c);
      expect(find.text('找到 3 部教材'), findsOneWidget);
      expect(find.text('CNN Artificial Intelligence'), findsOneWidget);
      expect(find.text('Other private'), findsNothing);
      expect(find.text('查詢可用教材'), findsNothing);
      await captureFeed('desktop-feed');
      final before = checks;
      await t.enterText(find.byType(TextField), 'ARTIFICIAL');
      await t.pumpAndSettle();
      expect(find.text('找到 1 部教材'), findsOneWidget);
      expect(find.text('CNN Artificial Intelligence'), findsOneWidget);
      expect(checks, before);
      expect(reads, 1);
      await tap(t, '開始學習');
      expect(find.text('Player: CNN Artificial Intelligence'), findsOneWidget);
      await t.pageBack();
      await t.pumpAndSettle();
      expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text,
        'ARTIFICIAL',
      );
      await t.tap(find.byTooltip('清除搜尋'));
      await t.pumpAndSettle();
      await tap(t, '全部來源');
      await tap(t, 'CNN');
      expect(find.text('找到 1 部教材'), findsOneWidget);
      await tap(t, '全部來源');
      await tap(t, '近七天');
      expect(find.text('找到 4 部教材'), findsOneWidget);
      await tap(t, '多選');
      await tap(t, '全選可下載');
      expect(find.text('下載所選 3 部教材'), findsOneWidget);
      await tap(t, '昨日');
      expect(find.text('找到 1 部教材'), findsOneWidget);
      expect(find.textContaining('下載所選'), findsNothing);
      expect(t.takeException(), isNull);
      expect(reads, 1);
    },
  );
  testWidgets(
    'empty and failed refresh stay on feed, compact filters and account isolation',
    (t) async {
      final start = taipeiCalendarDay(DateTime.now())
          .subtract(const Duration(hours: 8));
      final c = fixture([
        item('Yesterday fixture', start.subtract(const Duration(minutes: 1))),
      ]);
      await mount(t, c, size: const Size(390, 844), dark: true);
      expect(find.text('找到 0 部教材'), findsOneWidget);
      await tap(t, '改查近七天');
      expect(find.text('找到 1 部教材'), findsOneWidget);
      expect(find.text('來源 · 全部 4 個'), findsOneWidget);
      await tap(t, '來源 · 全部 4 個');
      expect(find.text('CNN'), findsOneWidget);
      await t.tap(find.byTooltip('搜尋教材'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), 'no match');
      await t.pumpAndSettle();
      expect(find.text('找到 0 部教材'), findsOneWidget);
      await t.tap(find.byTooltip('重新整理教材索引'));
      await t.pumpAndSettle();
      expect(find.textContaining('索引更新失敗'), findsOneWidget);
      c.read(testScope.notifier).change(AccountScope('different'));
      await t.pumpAndSettle();
      expect(find.text('Yesterday fixture'), findsNothing);
      expect(find.text('帳號或本機資料已變更，請返回教材庫重新查詢。'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets('compact 320px at 200 percent text does not overflow', (t) async {
    final c = fixture([]);
    await mount(t, c, size: const Size(320, 720), scale: 2);
    expect(find.text('今天學點什麼？'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
  testWidgets(
    'mobile populated feed with resume card and custom date cancellation',
    (t) async {
      final start = taipeiCalendarDay(DateTime.now())
          .subtract(const Duration(hours: 8));
      final recent = item(
        'How technology can help people learn',
        start,
        source: cnn,
      );
      final c = fixture([
        item(
          'New developments in the world of artificial intelligence',
          start.add(const Duration(minutes: 1)),
          source: cnn,
        ),
        recent,
        item('A closer look at the global economy', start),
      ], recent: RecentPlayback(material: recent, positionMs: 124000));
      await mount(t, c, size: const Size(390, 844));
      expect(find.byTooltip('繼續上次學習'), findsOneWidget);
      await captureFeed('mobile-feed');
      await t.tap(find.byTooltip('自訂日期'));
      await t.pumpAndSettle();
      expect(find.byType(DateRangePickerDialog), findsOneWidget);
      Navigator.of(t.element(find.byType(DateRangePickerDialog))).pop();
      await t.pumpAndSettle();
      expect(
        t.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '本日')).selected,
        isTrue,
      );
      await t.tap(find.byTooltip('繼續上次學習'));
      await t.pumpAndSettle();
      expect(
        find.text('Player: How technology can help people learn'),
        findsOneWidget,
      );
      await t.pageBack();
      await t.pumpAndSettle();
      expect(find.text('找到 3 部教材'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
}

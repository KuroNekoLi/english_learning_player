import 'package:english_learning_player/features/library/services/offline_material_verifier.dart';
import 'package:english_learning_player/core/db/account_database_providers.dart';
import 'package:english_learning_player/core/db/account_scope.dart';
import 'package:english_learning_player/core/design_system/editorial_theme.dart';
import 'package:english_learning_player/core/sync/sync_contracts.dart';
import 'package:english_learning_player/features/library/cloud_material_retrieval_view_model.dart';
import 'package:english_learning_player/features/library/domain/cloud_material_criteria.dart';
import 'package:english_learning_player/features/library/library_view_model.dart';
import 'package:english_learning_player/features/library/material_repository.dart';
import 'package:english_learning_player/features/library/widgets/cloud_material_retrieval_page.dart';
import 'package:english_learning_player/features/library/widgets/cloud_material_results_page.dart';
import 'package:english_learning_player/features/player/playback_history_provider.dart';
import 'package:english_learning_player/features/progress/domain/progress_models.dart';
import 'package:english_learning_player/features/sync/firebase_sync_dependencies.dart';
import 'package:english_learning_player/features/sync/firebase_sync_view_model.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

const bbc = bbcNewsChannelId;
const cnn = 'UCupvZG-5ko_eiXAupbDfxWw';
const capture = bool.fromEnvironment('ELP_RETRIEVAL_CAPTURE');
final scope = AccountScope('owner');
LearningMaterial item(
  String id,
  DateTime? date, {
  String owner = 'owner',
  String source = bbc,
  MaterialStatus status = MaterialStatus.cloudReady,
  bool cached = false,
  bool updated = false,
  bool platform = true,
}) => LearningMaterial(
  isPlatform: platform,
  id: id,
  ownerId: owner,
  title: id,
  audioAssetId: id,
  status: status,
  createdAt: DateTime.utc(2020),
  publishedAt: date,
  publishedAtPrecision: 'estimated',
  sourceChannelId: source,
  sourceChannelName: source == bbc ? 'BBC News' : 'CNN',
  hasOfflineAudio: cached,
  cloudAudioUpdateAvailable: updated,
  durationMs: 480000,
  subtitleTracks: const [
    MaterialSubtitleTrackSummary(
      languageTag: 'en',
      sourceName: 'en',
      isSelected: true,
    ),
    MaterialSubtitleTrackSummary(
      languageTag: 'zh-TW',
      sourceName: 'zh',
      isSelected: true,
    ),
  ],
);
final testScope = NotifierProvider<TestScope, AccountScope>(TestScope.new);

class TestScope extends Notifier<AccountScope> {
  @override
  AccountScope build() => scope;
  void change(AccountScope value) => state = value;
}

Future<void> tap(WidgetTester t, String label) async {
  final f = find.text(label).first;
  if (f.hitTestable().evaluate().isEmpty) {
    await t.ensureVisible(f);
  }
  await t.tap(f);
  await t.pumpAndSettle();
}

Future<void> setup(
  WidgetTester t,
  ProviderContainer container,
  Size size, {
  double scale = 1,
  bool dark = false,
}) async {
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
  await t.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: EditorialTheme.light,
        darkTheme: EditorialTheme.dark,
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        home: CloudMaterialCriteriaPage(
          scope: scope,
          openPlayer: (context, m) => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => Scaffold(appBar: AppBar(title: Text(m.id))),
            ),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
}

ProviderContainer containerFor(
  List<LearningMaterial> items, {
  List<PlaybackHistoryEntry> history = const [],
}) {
  final c = ProviderContainer(
    overrides: [
      accountScopeProvider.overrideWith((ref) => ref.watch(testScope)),
      libraryViewModelProvider.overrideWith((ref) async => items),
      playbackHistoryProvider.overrideWith((ref) async => history),
      firebaseSyncRuntimeProvider.overrideWith((ref) async => null),
      retrievalOfflineCheckProvider.overrideWithValue(
        (_, id) async => id == 'Cached report'
            ? OfflineMaterialReadiness.ready
            : OfflineMaterialReadiness.incomplete,
      ),
    ],
  );
  addTearDown(c.dispose);
  return c;
}

Future<void> shot(Type type, String name) async {
  if (capture) {
    await expectLater(
      find.byType(type),
      matchesGoldenFile('/tmp/elp-retrieval-integrated-$name.png'),
    );
  }
}

void main() {
  WidgetController.hitTestWarningShouldBeFatal = true;
  test('Taipei inclusive calendar dates, newest order, account/status/date exclusion, dedup', () {
    final now = DateTime.utc(2026, 12, 8, 22, 41);
    final start = DateTime.utc(2026, 12, 8, 16);
    final c = CloudMaterialCriteria.relative(
      {bbc, cnn},
      CloudMaterialPeriod.today,
      now,
    );
    final items = [
      item('start', start),
      item('last', DateTime.utc(2026, 12, 9, 15, 59), source: cnn),
      item('prior', start.subtract(const Duration(milliseconds: 1))),
      item('next', DateTime.utc(2026, 12, 9, 16)),
      item('unknown', null),
      item('local', start, status: MaterialStatus.localReady),
      item('other', start, owner: 'other'),
      item('start', start),
    ];
    expect(c.apply(items, 'owner').map((m) => m.id), ['last', 'start']);
    expect(
      CloudMaterialCriteria.relative(
        {bbc},
        CloudMaterialPeriod.yesterday,
        now,
      ).apply(items, 'owner').map((m) => m.id),
      ['prior'],
    );
    expect(
      CloudMaterialCriteria.relative(
        {bbc},
        CloudMaterialPeriod.sevenDays,
        now,
      ).startDay,
      DateTime.utc(2026, 12, 3),
    );
  });
  test(
    'download eligibility avoids cached and active, retries failed or outdated',
    () {
      final d = DateTime.utc(2026);
      final cached = item('a', d, cached: true);
      expect(canDownloadCloudMaterial(cached, null), false);
      expect(
        canDownloadCloudMaterial(
          item('a', d, cached: true, updated: true),
          null,
        ),
        true,
      );
      final active = CloudDownloadProgress(
        materialId: 'a',
        title: 'a',
        phase: CloudDownloadPhase.audio,
        bytesDownloaded: 1,
        totalBytes: 2,
      );
      final failed = CloudDownloadProgress(
        materialId: 'a',
        title: 'a',
        phase: CloudDownloadPhase.failed,
        bytesDownloaded: 1,
        totalBytes: 2,
      );
      expect(canDownloadCloudMaterial(item('a', d), active), false);
      expect(canDownloadCloudMaterial(cached, failed), true);
    },
  );
  test('refresh failure and duplicate guard without network', () async {
    final c = containerFor([]);
    final vm = c.read(firebaseSyncViewModelProvider.notifier);
    await Future.wait([
      vm.refreshCatalogForRetrieval(),
      vm.refreshCatalogForRetrieval(),
    ]);
    final state = c.read(firebaseSyncViewModelProvider);
    expect(state.catalogRefreshIssue, isNotNull);
    expect(state.catalogVerifiedAt, isNull);
    expect(state.syncing, false);
    final ctl = c.read(retrievalDownloadProvider.notifier);
    expect(await ctl.download(AccountScope('wrong'), {'a'}), 0);
    expect(c.read(retrievalDownloadProvider), isEmpty);
  });
  testWidgets(
    'real pages keep query and scroll after player route, select only downloadable',
    (t) async {
      final day = taipeiCalendarDay(DateTime.now())
          .subtract(const Duration(hours: 8));
      final cached = item(
        'Cached report',
        day.add(const Duration(hours: 2)),
        cached: true,
      );
      final items = [
        item('New report', day.add(const Duration(hours: 3))),
        cached,
        for (var i = 1; i <= 6; i++)
          item('Earlier report $i', day.add(Duration(minutes: i))),
        item('Unknown date', null),
        item('Local item', day, status: MaterialStatus.localReady),
        item('Foreign account', day, owner: 'other'),
        item('CNN news', day, source: cnn),
      ];
      final c = containerFor(
        items,
        history: [
          PlaybackHistoryEntry(
            material: cached,
            position: const LocalPlaybackPosition(
              materialId: 'Cached report',
              positionMs: 124000,
              lastPlayedAtMs: 1,
            ),
          ),
        ],
      );
      await setup(t, c, const Size(390, 844));
      expect(find.text('Bloomberg'), findsOneWidget);
      expect(find.text('WSJ'), findsOneWidget);
      expect(find.text('CNN'), findsOneWidget);
      await shot(CloudMaterialCriteriaPage, 'mobile-criteria');
      await tap(t, '查詢可用教材');
      expect(find.text('找到 8 部教材'), findsOneWidget);
      expect(find.text('Unknown date'), findsNothing);
      expect(find.text('本機索引 · 尚未確認最新雲端狀態'), findsOneWidget);
      await shot(CloudMaterialResultsPage, 'mobile-results');
      final scroll = find.byType(CustomScrollView);
      await t.drag(scroll, const Offset(0, -180));
      await t.pumpAndSettle();
      final f = find.text('繼續學習');
      if (f.hitTestable().evaluate().isEmpty) {
        await t.ensureVisible(f);
      }
      final pos = t.widget<CustomScrollView>(scroll).controller!.offset;
      await t.tap(f);
      await t.pumpAndSettle();
      expect(find.text('Cached report'), findsOneWidget);
      await t.pageBack();
      await t.pumpAndSettle();
      expect(
        t.widget<CustomScrollView>(scroll).controller!.offset,
        closeTo(pos, 1),
      );
      await t.drag(scroll, const Offset(0, 1800));
      await t.pumpAndSettle();
      await tap(t, '多選');
      await tap(t, '全選可下載');
      expect(find.text('下載所選 7 部教材'), findsOneWidget);
      await tap(t, '完成');
      await tap(t, '修改條件');
      expect(find.text('BBC News'), findsOneWidget);
      await tap(t, '昨日');
      await tap(t, '查詢可用教材');
      expect(find.text('本機索引尚未找到符合條件的教材'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets('empty today broadens to seven days and preserves source', (
    t,
  ) async {
    final day = taipeiCalendarDay(DateTime.now())
        .subtract(const Duration(hours: 8));
    final c = containerFor([
      item('Yesterday report', day.subtract(const Duration(hours: 1))),
    ]);
    await setup(t, c, const Size(390, 844));
    await tap(t, '查詢可用教材');
    expect(find.text('找到 0 部教材'), findsOneWidget);
    await shot(CloudMaterialResultsPage, 'mobile-today-empty');
    await tap(t, '改查近七天');
    expect(find.text('找到 1 部教材'), findsOneWidget);
    expect(find.text('Yesterday report'), findsOneWidget);
    await tap(t, '修改條件');
    expect(
      find.widgetWithText(ChoiceChip, '近七天').evaluate().single.widget,
      isA<ChoiceChip>().having((w) => w.selected, 'selected', true),
    );
    expect(t.takeException(), isNull);
  });
  testWidgets('cached partial lesson remains eligible for supplement', (
    t,
  ) async {
    final day = taipeiCalendarDay(DateTime.now())
        .subtract(const Duration(hours: 8));
    final c = containerFor([
      item('Partial report', day, cached: true),
      item('Cached report', day, cached: true),
    ]);
    await setup(t, c, const Size(390, 844));
    await tap(t, '查詢可用教材');
    expect(find.text('離線資源待補齊'), findsOneWidget);
    expect(find.text('已完整下載'), findsOneWidget);
    expect(find.text('補齊教材'), findsOneWidget);
    await tap(t, '多選');
    await tap(t, '全選可下載');
    expect(find.text('下載所選 1 部教材'), findsOneWidget);
  });
  testWidgets('account switch hides previous data and refuses old route', (
    t,
  ) async {
    final day = taipeiCalendarDay(DateTime.now())
        .subtract(const Duration(hours: 8));
    final c = containerFor([item('Private report', day)]);
    await setup(t, c, const Size(1280, 800), dark: true);
    await shot(CloudMaterialCriteriaPage, 'desktop-dark-criteria');
    await tap(t, '查詢可用教材');
    expect(find.text('Private report'), findsOneWidget);
    await shot(CloudMaterialResultsPage, 'desktop-dark-results');
    c.read(testScope.notifier).change(AccountScope('new-owner'));
    await t.pumpAndSettle();
    expect(find.text('Private report'), findsNothing);
    expect(find.text('帳號或本機資料已變更，請返回教材庫重新查詢。'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
  testWidgets('320 logical width, 200 percent font and manual refresh error', (
    t,
  ) async {
    final c = containerFor([]);
    await setup(t, c, const Size(320, 600), scale: 2);
    await tap(t, '查詢可用教材');
    await t.tap(find.byTooltip('重新整理教材索引'));
    await t.pumpAndSettle();
    expect(find.textContaining('索引更新失敗'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}

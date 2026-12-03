import 'package:english_learning_player/core/design_system/editorial_theme.dart';
import 'package:english_learning_player/features/sync/data/sync_diagnostics.dart';
import 'package:english_learning_player/features/sync/firebase_sync_view_model.dart';
import 'package:english_learning_player/features/sync/widgets/sync_diagnostics_panel.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  final now = DateTime(2026, 12, 3, 8, 15);
  final queue = SyncQueueSnapshot(
    [
      SyncQueueGroup(
        kind: 'progress',
        state: 'queued',
        count: 3,
        errorCode: 'network_unavailable',
        attempts: 2,
        nextRetryAt: now.add(const Duration(minutes: 1)),
      ),
      const SyncQueueGroup(
        kind: 'progress',
        state: 'needsAttention',
        count: 2,
        errorCode: 'firebase_http_403',
        attempts: 8,
      ),
      const SyncQueueGroup(kind: 'learning', state: 'queued', count: 4),
      const SyncQueueGroup(
        kind: 'standaloneSubtitle',
        state: 'leased',
        count: 1,
      ),
      const SyncQueueGroup(kind: 'wordBank', state: 'queued', count: 2),
    ],
    now,
    lastCompletedAt: now.subtract(const Duration(minutes: 2)),
  );

  Future<void> mount(
    WidgetTester tester,
    FirebaseSyncViewState state, {
    bool readOnly = false,
    double scale = 1.0,
    ThemeMode mode = ThemeMode.light,
    double width = 390,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      MaterialApp(
        theme: EditorialTheme.light,
        darkTheme: EditorialTheme.dark,
        themeMode: mode,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Scaffold(
          appBar: AppBar(title: const Text('帳號與同步')),
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [SyncDiagnosticsPanel(state: state, readOnly: readOnly)],
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets(
    'reports phase progress and durable retry counts, not a false percent',
    (tester) async {
      await mount(
        tester,
        FirebaseSyncViewState(
          phase: SyncPhase.hydration,
          hydrated: 6,
          catalogTotal: 20,
          queue: queue,
          status: '播放進度暫時失敗，操作已留在佇列。',
        ),
      );
      expect(find.text('目前：驗證字幕、教材與續播進度'), findsOneWidget);
      expect(find.text('已處理 6 / 20 篇教材（不代表全部成功）'), findsOneWidget);
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        0.3,
      );
      expect(find.text('本機未完成操作：12 筆'), findsOneWidget);
      expect(find.textContaining('需處理 2'), findsOneWidget);
      expect(find.textContaining('代碼：network_unavailable'), findsNothing);
      expect(find.textContaining('有 2 筆操作需要處理'), findsOneWidget);
      await tester.tap(find.text('各類操作與診斷詳情'));
      await tester.pumpAndSettle();
      expect(find.textContaining('代碼：network_unavailable'), findsOneWidget);
      expect(find.textContaining('代碼：firebase_http_403'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'read-only and failed diagnostic snapshot never claim zero or expose queue',
    (tester) async {
      await mount(tester, FirebaseSyncViewState(queue: queue), readOnly: true);
      expect(find.textContaining('唯讀帳號只接收'), findsOneWidget);
      expect(find.textContaining('本機未完成操作'), findsNothing);
      await mount(
        tester,
        const FirebaseSyncViewState(diagnosticsUnavailable: true),
      );
      expect(find.text('暫時無法讀取本機佇列；不影響同步。'), findsOneWidget);
      expect(find.textContaining('本機未完成操作'), findsNothing);
    },
  );

  testWidgets('320px and double text scales keep diagnostics readable', (
    tester,
  ) async {
    await mount(
      tester,
      FirebaseSyncViewState(queue: queue),
      width: 320,
      scale: 2,
      mode: ThemeMode.dark,
    );
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(
      find.text('各類操作與診斷詳情'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('各類操作與診斷詳情'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.textContaining('代碼：firebase_http_403'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(tester.takeException(), isNull);
  });

  for (final sample in [
    (
      name: 'sync_retry_mobile_light',
      phase: SyncPhase.progress,
      mode: ThemeMode.light,
      hydrated: 0,
      total: 0,
      expanded: false,
    ),
    (
      name: 'sync_hydration_mobile_dark',
      phase: SyncPhase.hydration,
      mode: ThemeMode.dark,
      hydrated: 120,
      total: 300,
      expanded: false,
    ),
    (
      name: 'sync_details_mobile_light',
      phase: SyncPhase.progress,
      mode: ThemeMode.light,
      hydrated: 0,
      total: 0,
      expanded: true,
    ),
  ]) {
    testWidgets('observability screenshot ${sample.name}', (tester) async {
      await tester.runAsync(() async {
        for (final entry in {
          'Inter': 'Inter.ttf',
          'Source Serif 4': 'SourceSerif4.ttf',
          'Noto Sans TC': 'NotoSansTC.ttf',
          'MaterialIcons': 'fonts/MaterialIcons-Regular.otf',
        }.entries) {
          final asset = entry.key == 'MaterialIcons'
              ? entry.value
              : 'assets/fonts/${entry.value}';
          await (FontLoader(entry.key)..addFont(rootBundle.load(asset))).load();
        }
      });
      await mount(
        tester,
        FirebaseSyncViewState(
          phase: sample.phase,
          queue: queue,
          status: '播放進度暫時失敗，操作已留在佇列。',
          hydrated: sample.hydrated,
          catalogTotal: sample.total,
        ),
        mode: sample.mode,
      );
      if (sample.expanded) {
        await tester.tap(find.text('各類操作與診斷詳情'));
        await tester.pump(const Duration(milliseconds: 300));
      }
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(Scaffold),
        matchesGoldenFile('goldens/${sample.name}.png'),
      );
    });
  }
}

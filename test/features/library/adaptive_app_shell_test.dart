import 'package:english_learning_player/app/adaptive_app_shell.dart';
import 'package:english_learning_player/core/db/account_database_providers.dart';
import 'package:english_learning_player/core/db/account_scope.dart';
import 'package:english_learning_player/core/design_system/editorial_theme.dart';
import 'package:english_learning_player/features/dictionary/dictionary_dependencies.dart';
import 'package:english_learning_player/features/library/library_view_model.dart';
import 'package:english_learning_player/features/player/recent_playback_provider.dart';
import 'package:english_learning_player/features/sync/firebase_sync_dependencies.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:english_learning_player/features/sync/firebase_sync_view_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:material_ui/material_ui.dart';

import 'cloud_material_retrieval_test.dart' show item, testScope, scope;

void main() {
  testWidgets(
    'shell retains real criteria and word bank across navigation and resize; clears on scope and reset',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(390, 844);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      SharedPreferences.setMockInitialValues({});
      var wordReads = 0;
      var entryRefreshes = 0;
      final recent = item('recent fixture', DateTime.utc(2026, 12, 9));
      final container = ProviderContainer(
        overrides: [
          accountScopeProvider.overrideWith((ref) => ref.watch(testScope)),
          libraryViewModelProvider.overrideWith(
            (ref) async => [item('Daily source', DateTime.utc(2026, 12, 19))],
          ),
          recentPlaybackProvider.overrideWith(
            (ref) async => RecentPlayback(material: recent, positionMs: 252000),
          ),
          savedDictionaryWordsProvider.overrideWith((ref) async {
            wordReads++;
            return [];
          }),
          firebaseSyncRuntimeProvider.overrideWith((ref) async => null),
          wordBankEntryRefreshProvider.overrideWithValue(() async {
            entryRefreshes++;
          }),
        ],
      );
      addTearDown(container.dispose);
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: EditorialTheme.light,
            home: const AdaptiveAppShell(
              signedIn: true,
              library: Scaffold(body: Text('Library fixture')),
              settings: Scaffold(body: Text('Settings fixture')),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('app-navigation-bottom')),
        findsOneWidget,
      );
      expect(find.text('Newsroom'), findsOneWidget);
      expect(find.text('Daily source'), findsWidgets);
      expect(find.text('完整精讀'), findsNothing);
      expect(find.text('開始聽讀'), findsOneWidget);
      expect(find.text('選讀'), findsNothing);
      expect(find.text('Can You Trust an AI Quote?'), findsNothing);
      await t.tap(find.widgetWithText(NavigationDestination, '我的'));
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('共用雲端教材'));
      await t.tap(find.text('共用雲端教材'));
      await t.pumpAndSettle();
      expect(find.text('共用雲端教材'), findsOneWidget);
      expect(find.text('查詢可用教材'), findsNothing);
      expect(wordReads, 0);
      expect(entryRefreshes, 0);
      expect(find.text('recent fixture'), findsWidgets);
      await t.tap(find.text('近七天'));
      await t.pumpAndSettle();
      expect(
        t.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '近七天')).selected,
        isTrue,
      );
      await t.tap(find.widgetWithText(NavigationDestination, '我的'));
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('單字庫'));
      await t.tap(find.text('單字庫'));
      await t.pumpAndSettle();
      expect(find.text('我的單字庫'), findsOneWidget);
      expect(wordReads, 1);
      expect(entryRefreshes, 1);
      expect(find.text('recent fixture'), findsWidgets);
      t.view.physicalSize = const Size(1280, 800);
      await t.pumpAndSettle();
      expect(entryRefreshes, 1);
      expect(find.byType(NavigationBar), findsNothing);
      await t.tap(find.widgetWithText(TextButton, '我的').first);
      await t.pumpAndSettle();
      await t.tap(find.text('共用雲端教材'));
      await t.pumpAndSettle();
      expect(
        t.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '近七天')).selected,
        isTrue,
      );
      t.view.physicalSize = const Size(800, 390);
      await t.pumpAndSettle();
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(t.takeException(), isNull);
      t.view.physicalSize = const Size(390, 844);
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(NavigationDestination, '我的'));
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('單字庫'));
      await t.tap(find.text('單字庫'));
      await t.pumpAndSettle();
      expect(wordReads, 1);
      expect(entryRefreshes, 2);
      container.read(testScope.notifier).change(AccountScope('other'));
      await t.pumpAndSettle();
      expect(find.text('recent fixture'), findsNothing);
      expect(find.text('Can You Trust an AI Quote?'), findsNothing);
      await t.tap(find.widgetWithText(NavigationDestination, '我的'));
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('共用雲端教材'));
      await t.tap(find.text('共用雲端教材'));
      await t.pumpAndSettle();
      expect(entryRefreshes, 2);
      expect(
        t.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '本日')).selected,
        isTrue,
      );
      container.read(localResetGateProvider.notifier).setBusy(true);
      await t.pumpAndSettle();
      expect(find.byType(NavigationBar), findsNothing);
      container.read(localResetGateProvider.notifier).setBusy(false);
      container.read(testScope.notifier).change(scope);
      await t.pumpAndSettle();
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
}

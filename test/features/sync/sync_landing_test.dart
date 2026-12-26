import 'package:english_learning_player/core/db/account_database_providers.dart';
import 'package:english_learning_player/core/db/account_scope.dart';
import 'package:english_learning_player/core/firebase/firebase_endpoint.dart';
import 'package:english_learning_player/features/sync/firebase_sync_dependencies.dart';
import 'package:english_learning_player/features/sync/firebase_sync_view_model.dart';
import 'package:english_learning_player/features/sync/sync_preference.dart';
import 'package:english_learning_player/features/sync/widgets/sync_consent_controls.dart';
import 'package:english_learning_player/features/sync/widgets/sync_landing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../fakes/fake_sync_preference.dart';

void main() {
  test(
    'visible feed refresh honors opt-in and a failed attempt is cooled down',
    () async {
      final storage = FakeSyncPreferencePersistence();
      const key = (uid: 'alice', project: 'example-project');
      final c = ProviderContainer(
        overrides: [
          accountScopeProvider.overrideWithValue(AccountScope(key.uid)),
          syncPreferenceStoreProvider.overrideWith((ref) async => storage),
          firebaseMediaEndpointProvider.overrideWithValue(
            FirebaseEndpoint(
              project: key.project,
              apiKey: 'test',
              bucket: 'example-project.firebasestorage.app',
            ),
          ),
          firebaseSyncRuntimeProvider.overrideWith((ref) async => null),
        ],
      );
      addTearDown(c.dispose);
      final pref = syncPreferenceProvider(key);
      final sub = c.listen(pref, (_, _) {});
      addTearDown(sub.close);
      await c.read(pref.future);
      var started = 0;
      final observer = c.listen(firebaseSyncViewModelProvider, (before, after) {
        if (before?.syncing != true && after.syncing) started++;
      });
      addTearDown(observer.close);
      final vm = c.read(firebaseSyncViewModelProvider.notifier);
      await vm.refreshCatalogIfStale();
      expect(started, 0);
      await c.read(pref.notifier).choose(SyncPreference.enabled);
      await vm.refreshCatalogIfStale();
      expect(started, 1);
      expect(
        c.read(firebaseSyncViewModelProvider).catalogRefreshIssue,
        isNotNull,
      );
      await vm.refreshCatalogIfStale();
      expect(started, 1);
    },
  );
  testWidgets('lands on library immediately and starts sync only after opt-in', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final storage = FakeSyncPreferencePersistence();
    var runs = 0;
    const key = (uid: 'alice', project: 'example-project');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          accountScopeProvider.overrideWithValue(AccountScope(key.uid)),
          syncPreferenceStoreProvider.overrideWith((ref) async => storage),
          firebaseMediaEndpointProvider.overrideWithValue(
            FirebaseEndpoint(
              project: key.project,
              apiKey: 'test',
              bucket: 'example-project.firebasestorage.app',
            ),
          ),
          firebaseSyncRuntimeProvider.overrideWith((ref) async {
            runs++;
            return null;
          }),
        ],
        child: MaterialApp(
          home: SyncLanding(
            uid: key.uid,
            library: Scaffold(
              body: Column(
                children: [
                  const Text('教材庫'),
                  SyncConsentControls(
                    preferenceKey: key,
                    busy: false,
                    onSync: () async {},
                  ),
                ],
              ),
            ),
            accountPage: const Scaffold(body: Text('帳號頁')),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('教材庫'), findsOneWidget);
    expect(find.text('帳號頁'), findsNothing);
    expect(find.text('開啟同步'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    expect(runs, 0);
    await tester.tap(find.text('開啟同步'));
    await tester.pumpAndSettle();
    expect(storage.choices[key], SyncPreference.enabled);
    expect(find.text('教材庫'), findsOneWidget);
    expect(runs, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

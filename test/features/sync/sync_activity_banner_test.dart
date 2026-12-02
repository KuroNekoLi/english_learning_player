import 'package:english_learning_player/core/design_system/editorial_theme.dart';
import 'package:english_learning_player/core/db/account_database_providers.dart';
import 'package:english_learning_player/core/db/account_scope.dart';
import 'package:english_learning_player/features/sync/firebase_sync_view_model.dart';
import 'package:english_learning_player/features/sync/widgets/sync_activity_banner.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('sync activity survives leaving the account sync page', () async {
    final container = ProviderContainer(
      overrides: [
        accountScopeProvider.overrideWithValue(AccountScope('test-account')),
      ],
    );
    addTearDown(container.dispose);
    final subscription = container.listen(
      firebaseSyncViewModelProvider,
      (_, _) {},
    );
    container.read(firebaseSyncViewModelProvider.notifier).state =
        const FirebaseSyncViewState(syncing: true);

    subscription.close();
    await Future<void>.delayed(Duration.zero);

    expect(container.read(firebaseSyncViewModelProvider).syncing, isTrue);
  });

  testWidgets('shows active sync on the library and hides when idle', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: EditorialTheme.light,
        home: const Scaffold(
          body: SyncActivityBanner(syncing: true, downloading: false),
        ),
      ),
    );

    expect(find.text('教材同步中…'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        theme: EditorialTheme.light,
        home: const Scaffold(
          body: SyncActivityBanner(syncing: false, downloading: false),
        ),
      ),
    );
    expect(find.text('教材同步中…'), findsNothing);
  });

  testWidgets('distinguishes offline media downloads from catalog sync', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: EditorialTheme.light,
        home: const Scaffold(
          body: SyncActivityBanner(syncing: false, downloading: true),
        ),
      ),
    );

    expect(find.text('教材下載中…'), findsOneWidget);
  });
}

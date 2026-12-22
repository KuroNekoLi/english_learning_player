import 'package:english_learning_player/core/db/account_database_providers.dart';
import 'package:english_learning_player/core/db/account_scope.dart';
import 'package:english_learning_player/features/listening_edition/news/news_view_model.dart';
import 'package:english_learning_player/features/listening_edition/news/shared_newsroom_client.dart';
import 'package:english_learning_player/features/sync/firebase_sync_view_model.dart';
import 'package:english_learning_player/features/sync/widgets/sync_diagnostics_panel.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'issue_test.dart' show example;

class _Index extends Fake implements SharedNewsroomClient {
  bool offline = true;

  @override
  Future<List<Map<String, dynamic>>> load({DateTime? day}) async {
    if (offline) throw StateError('offline');
    return [
      {
        ...example(702),
        'issuedAt': '2026-12-21T00:00:00Z',
        'materialId': 'shared',
        'editionId': '0123456789abcdef1234',
      },
    ];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('a failed initial issue is retryable and failed refresh preserves the last issue', () async {
    SharedPreferences.setMockInitialValues({});
    final remote = _Index();
    final container = ProviderContainer(
      overrides: [
        accountScopeProvider.overrideWithValue(AccountScope('alice')),
        sharedNewsroomClientProvider.overrideWithValue(remote),
      ],
    );
    addTearDown(container.dispose);
    expect(await container.read(newsProvider.future), isEmpty);
    final feed = container.read(newsProvider.notifier);
    expect(feed.sharedUnavailable, isTrue);
    remote.offline = false;
    await feed.refresh();
    expect(feed.sharedUnavailable, isFalse);
    final loaded = container.read(newsProvider).requireValue;
    expect(loaded.single.story.cloudMaterialId, 'shared');
    remote.offline = true;
    await expectLater(feed.refresh(), throwsStateError);
    expect(container.read(newsProvider).requireValue, same(loaded));
  });

  testWidgets('library failures stay actionable in account diagnostics', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SyncDiagnosticsPanel(
              state: FirebaseSyncViewState(
                catalogRefreshIssue: '同步失敗（test_code）',
              ),
              readOnly: false,
            ),
          ),
        ),
      ),
    );
    expect(find.textContaining('test_code'), findsOneWidget);
    expect(find.textContaining('上次的教材'), findsNothing);
  });
}

import 'package:drift/native.dart';
import 'package:english_learning_player/core/db/account_database_providers.dart';
import 'package:english_learning_player/core/db/account_scope.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/features/dictionary/data/word_bank_repository.dart';
import 'package:english_learning_player/features/dictionary/dictionary_dependencies.dart';
import 'package:english_learning_player/features/dictionary/domain/word.dart';
import 'package:english_learning_player/features/dictionary/widgets/word_bank_conflict_banner.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('explicit retry restores pending intent and removes banner', (
    tester,
  ) async {
    final db = LocalDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final bank = WordBankRepository(db, ownerId: 'alice');
    await bank.save(
      const Word(
        word: 'inflation',
        pronunciations: WordPronunciations(),
        entries: [],
      ),
    );
    final local = (await bank.pending()).single.change;
    await bank.acceptConflict(local, (
      word: local.word,
      payload: '',
      savedAtMs: 1,
      revision: local.revision + 1,
      opId: 'remote-delete',
    ));
    final container = ProviderContainer(
      overrides: [
        accountScopeProvider.overrideWithValue(AccountScope('alice')),
        wordBankRepositoryProvider.overrideWith((ref) async => bank),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(body: WordBankConflictBanner()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('重新收藏'), findsOneWidget);
    await tester.tap(find.text('重新收藏'));
    await tester.pumpAndSettle();
    expect(find.text('重新收藏'), findsNothing);
    expect((await bank.pending()).single.change.payload, local.payload);
    expect(await bank.conflicts.list(), isEmpty);
  });
}

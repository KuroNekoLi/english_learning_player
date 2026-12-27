import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/account/account_scope_providers.dart';
import '../../../core/analytics/analytics_service.dart';
import '../../../core/db/account_database_providers.dart';
import '../data/word_bank_repository.dart';
import '../domain/original_word_context.dart';
import '../domain/saved_dictionary_word.dart';
import '../domain/word.dart';

final wordBankConflictsProvider =
    FutureProvider.autoDispose<List<WordBankConflict>>((ref) async {
      if (!ref.watch(canEditWordBankProvider) ||
          ref.watch(localResetGateProvider)) {
        return [];
      }
      // Re-read after the canonical word bank changes, including sync acceptance.
      await ref.watch(savedDictionaryWordsProvider.future);
      final bank = await ref.watch(wordBankRepositoryProvider.future);
      if (!ref.mounted) return [];
      return bank.conflicts.list();
    }, retry: (_, _) => null);

final wordBankRepositoryProvider =
    FutureProvider.autoDispose<WordBankRepository>((ref) async {
      final owner = ref.watch(accountScopeProvider).ownerId;
      final database = await ref.watch(localDatabaseProvider.future);
      return WordBankRepository(database, ownerId: owner);
    }, retry: (_, _) => null);

final savedDictionaryWordsProvider =
    FutureProvider.autoDispose<List<SavedDictionaryWord>>((ref) async {
      final repository = await ref.watch(wordBankRepositoryProvider.future);
      return repository.list();
    }, retry: (_, _) => null);

/// A normalized lookup set shared by all visible transcript rows.
final savedDictionaryWordKeysProvider = Provider.autoDispose<Set<String>>((
  ref,
) {
  final words = ref.watch(savedDictionaryWordsProvider).asData?.value;
  return Set.unmodifiable(
    words?.map(
          (entry) => entry.key.trim().toLowerCase().replaceAll('’', "'"),
        ) ??
        const <String>[],
  );
});

final canEditWordBankProvider = Provider<bool>((ref) {
  final account = ref.watch(accountScopeProvider);
  return account.ownerId == account.cloudUid;
});

final updateSavedDictionaryWordProvider =
    Provider<
      Future<void> Function(
        Word, {
        required bool save,
        OriginalWordContext? context,
      })
    >((ref) {
      return (word, {required save, context}) async {
        final scope = ref.read(accountScopeProvider);
        if (!ref.read(canEditWordBankProvider)) {
          throw StateError('The word bank is read-only for this account.');
        }
        bool isCurrent() {
          if (!ref.mounted) return false;
          final current = ref.read(accountScopeProvider);
          return current.ownerId == scope.ownerId &&
              current.cloudUid == scope.cloudUid;
        }

        final repository = await ref.read(wordBankRepositoryProvider.future);
        if (!isCurrent() || repository.ownerId != scope.ownerId) {
          throw StateError('The selected account has changed.');
        }
        if (save) {
          await repository.save(word, context: context);
        } else if (context != null) {
          await repository.attachContext(word.word, context);
        } else {
          await repository.remove(word.word);
        }
        if (isCurrent()) {
          ref.invalidate(savedDictionaryWordsProvider);
          if (save) {
            ref
                .read(analyticsServiceProvider)
                .record(AnalyticsEvent.vocabularySave);
          }
        }
      };
    });

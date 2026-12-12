import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/db/account_database_providers.dart';
import '../data/word_bank_repository.dart';
import '../dictionary_dependencies.dart';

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

final class WordBankConflictBanner extends ConsumerStatefulWidget {
  const WordBankConflictBanner({super.key});
  @override
  ConsumerState<WordBankConflictBanner> createState() => _BannerState();
}

final class _BannerState extends ConsumerState<WordBankConflictBanner> {
  bool _busy = false;
  Future<void> _resolve(
    WordBankConflict conflict, {
    required bool retry,
  }) async {
    if (_busy ||
        !ref.read(canEditWordBankProvider) ||
        ref.read(localResetGateProvider)) {
      return;
    }
    final scope = ref.read(accountScopeProvider);
    bool current() =>
        mounted &&
        !ref.read(localResetGateProvider) &&
        ref.read(canEditWordBankProvider) &&
        ref.read(accountScopeProvider).ownerId == scope.ownerId &&
        ref.read(accountScopeProvider).cloudUid == scope.cloudUid;
    setState(() => _busy = true);
    try {
      final bank = await ref.read(wordBankRepositoryProvider.future);
      if (!current() || bank.ownerId != scope.ownerId) return;
      if (retry) {
        final applied = await bank.conflicts.retry(conflict.local.opId);
        if (!mounted || !current()) return;
        if (!applied) {
          ScaffoldMessenger.maybeOf(context)
              ?.showSnackBar(const SnackBar(content: Text('資料已變更，請重新收藏或刪除。')));
        }
      } else {
        await bank.conflicts.dismiss(conflict.local.opId);
      }
      if (current()) {
        ref.invalidate(savedDictionaryWordsProvider);
        ref.invalidate(wordBankConflictsProvider);
      }
    } catch (_) {
      if (mounted && current()) {
        ScaffoldMessenger.maybeOf(context)
            ?.showSnackBar(const SnackBar(content: Text('操作未完成，請重試。')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final conflicts =
        ref.watch(wordBankConflictsProvider).asData?.value ?? const [];
    if (conflicts.isEmpty) return const SizedBox.shrink();
    final first = conflicts.first, save = first.local.payload.isNotEmpty;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('有尚待確認的收藏操作', style: Theme.of(context).textTheme.titleSmall),
            Text('${first.local.word}：其他裝置已更新，原本的本機操作仍保留。'),
            Wrap(
              spacing: 8,
              children: [
                TextButton(
                  onPressed: _busy ? null : () => _resolve(first, retry: true),
                  child: Text(save ? '重新收藏' : '重新刪除'),
                ),
                TextButton(
                  onPressed: _busy ? null : () => _resolve(first, retry: false),
                  child: const Text('保留目前版本'),
                ),
              ],
            ),
            if (conflicts.length > 1)
              Text('另有 ${conflicts.length - 1} 筆以上待確認操作'),
          ],
        ),
      ),
    );
  }
}

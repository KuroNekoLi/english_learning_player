import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/db/account_database_providers.dart';
import '../edition_view_model.dart';
import '../practice_view_model.dart';
import 'news_catalog.dart';
import 'news_repository.dart';

final newsProvider = AsyncNotifierProvider<NewsCatalog, List<Article>>(
  NewsCatalog.new,
);

class NewsCatalog extends AsyncNotifier<List<Article>> {
  @override
  Future<List<Article>> build() =>
      NewsRepository.load(ref.watch(accountScopeProvider).storageKey);
  Future<Article?> add({bool podcast = false}) async {
    final profile = ref.read(accountScopeProvider).storageKey;
    bool current() =>
        ref.mounted &&
        !ref.read(localResetGateProvider) &&
        ref.read(accountScopeProvider).storageKey == profile;
    final entry = await NewsRepository.importFile(
      profile,
      current,
      podcast: podcast,
    );
    if (entry == null || !current()) return null;
    final old = state.requireValue;
    state = AsyncData([...old.where((a) => a.id != entry.id), entry]);
    return entry;
  }
}

List<Hit> savedHits(List<Article> items, Journal j) {
  final index = {
    for (final a in items)
      for (int i = 0; i < a.story.lines.length; i++)
        a.story.clip(i).key: (article: a, index: i),
  };
  return [
    for (final k in j.saved)
      if (index.containsKey(k)) index[k]!,
  ];
}

extension NewsActions on WidgetRef {
  void play(Hit hit) {
    if (hit.article.playable) {
      read(practiceProvider.notifier).review([hit.clip]);
    }
  }

  void stopNews() {
    if (read(practiceProvider.exists) &&
        read(practiceProvider).queue.isNotEmpty) {
      read(practiceProvider.notifier).resetPreview();
    }
  }

  void markHard(Hit hit) {
    final j = read(editionProvider);
    final vm = read(editionProvider.notifier);
    if (!j.saved.contains(hit.clip.key)) vm.bookmark(hit.clip.key);
    vm.rate(hit.clip, false);
  }
}

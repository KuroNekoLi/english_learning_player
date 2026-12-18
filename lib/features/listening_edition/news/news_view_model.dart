import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../edition_view_model.dart';
import '../practice_view_model.dart';
import 'news_catalog.dart';
import 'news_repository.dart';

final newsProvider = AsyncNotifierProvider<NewsCatalog, List<Article>>(
  NewsCatalog.new,
);

class NewsCatalog extends AsyncNotifier<List<Article>> {
  @override
  Future<List<Article>> build() => NewsRepository.load();
  Future<Article?> add() async {
    final entry = await NewsRepository.importFile();
    if (entry == null || !ref.mounted) return null;
    final old = state.requireValue;
    final same = old.where((a) => a.id == entry.id).firstOrNull;
    if (same != null) return same;
    state = AsyncData([...old, entry]);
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

  void stopNews() => read(practiceProvider.notifier).resetPreview();
  void markHard(Hit hit) {
    final j = read(editionProvider);
    final vm = read(editionProvider.notifier);
    if (!j.saved.contains(hit.clip.key)) vm.bookmark(hit.clip.key);
    vm.rate(hit.clip, false);
  }
}

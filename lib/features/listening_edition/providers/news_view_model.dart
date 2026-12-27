import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/account/account_scope_providers.dart';
import 'edition_view_model.dart';
import 'practice_view_model.dart';
import '../domain/news_catalog.dart';
import '../data/news_repository.dart';
import '../data/shared_newsroom_client.dart';

final newsProvider = AsyncNotifierProvider<NewsCatalog, List<Article>>(
  NewsCatalog.new,
);

final publicNewsTeasersProvider = Provider<List<NewsTeaser>>((ref) {
  ref.watch(newsProvider);
  return ref.read(newsProvider.notifier).teasers;
});

class NewsCatalog extends AsyncNotifier<List<Article>> {
  // Personal library sync runs independently of the shared edition.
  bool _sharedUnavailable = false;
  bool get sharedUnavailable => _sharedUnavailable;
  List<NewsTeaser> _teasers = const [];
  List<NewsTeaser> get teasers => _teasers;

  @override
  Future<List<Article>> build() async {
    final profile = ref.watch(accountScopeProvider).storageKey;
    final remote = ref.watch(sharedNewsroomClientProvider);
    final showcase = ref.watch(publicShowcaseClientProvider);
    final request = ++_version;
    _sharedUnavailable = false;
    _teasers = const [];
    final local = await NewsRepository.load(profile);
    if (remote == null) {
      if (showcase == null) return local;
      try {
        final data = await showcase.load();
        if (ref.mounted && request == _version) _teasers = data.teasers;
        final originals = data.rows
            .map((row) => Article.parse(row, shared: true))
            .where((article) => article.podcast)
            .toList();
        final ids = originals.map((a) => a.issue?.materialId).toSet();
        return [
          ...originals,
          ...local.where((a) => !ids.contains(a.issue?.materialId)),
        ];
      } catch (_) {
        // Keep local/debug items available even when public endpoint is unreachable.
        return local;
      }
    }
    try {
      return await _mergeShared(local, remote);
    } catch (_) {
      if (ref.mounted && request == _version) _sharedUnavailable = true;
      return local;
    }
  }

  Future<List<Article>> _mergeShared(
    List<Article> local,
    SharedNewsroomClient? remote,
  ) async {
    if (remote == null) return local;
    final shared = (await remote.load())
        .map((data) => Article.parse(data, shared: true))
        .toList();
    final sharedIds = shared
        .map((article) => article.issue!.materialId)
        .toSet();
    return [
      ...shared,
      ...local.where(
        (article) => !sharedIds.contains(article.issue?.materialId),
      ),
    ];
  }

  int _version = 0;
  List<DateTime> get archiveDays =>
      ref.read(sharedNewsroomClientProvider)?.archiveDays ?? const [];

  Future<void> loadDay(DateTime day) async {
    final remote = ref.read(sharedNewsroomClientProvider);
    if (remote == null || !remote.archiveDays.contains(day)) return;
    final request = ++_version;
    final rows = await remote.load(day: day);
    if (!ref.mounted ||
        request != _version ||
        !identical(remote, ref.read(sharedNewsroomClientProvider)) ||
        ref.read(localResetGateProvider)) {
      return;
    }
    final articles = rows
        .map((row) => Article.parse(row, shared: true))
        .toList();
    if (articles.isEmpty) throw const FormatException('目前沒有可用的往期教材');
    final ids = articles.map((a) => a.issue!.materialId).toSet();
    state = AsyncData([
      ...state.requireValue.where((a) => !ids.contains(a.issue?.materialId)),
      ...articles,
    ]);
  }

  Future<void> refresh() async {
    final request = ++_version;
    final scope = ref.read(accountScopeProvider);
    final remote = ref.read(sharedNewsroomClientProvider);
    final local = await NewsRepository.load(scope.storageKey, strict: true);
    final items = await _mergeShared(local, remote);
    if (ref.mounted &&
        request == _version &&
        identical(ref.read(sharedNewsroomClientProvider), remote) &&
        ref.read(accountScopeProvider).storageKey == scope.storageKey &&
        !ref.read(localResetGateProvider)) {
      _sharedUnavailable = false;
      state = AsyncData(items);
    }
  }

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
    _version++;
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

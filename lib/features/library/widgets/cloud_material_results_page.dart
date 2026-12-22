import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/db/account_database_providers.dart';
import '../../../core/db/account_scope.dart';
import '../../../core/design_system/editorial_components.dart';
import '../../player/playback_history_provider.dart';
import '../../sync/firebase_sync_view_model.dart';
import '../cloud_material_retrieval_view_model.dart';
import '../domain/cloud_material_criteria.dart';
import '../library_view_model.dart';
import '../material_repository.dart';
import '../services/offline_material_verifier.dart';
import 'cloud_material_retrieval_components.dart';
import 'cloud_material_result_row.dart';

final class CloudMaterialResultsPage extends ConsumerStatefulWidget {
  const CloudMaterialResultsPage({
    super.key,
    required this.scope,
    required this.criteria,
    required this.sources,
    required this.openPlayer,
    this.feedHeader,
    this.titleQuery = '',
    this.onClearFilters,
    this.onSignIn,
    this.onBroaden,
  }) : assert(feedHeader == null || onClearFilters != null);
  final AccountScope scope;
  final CloudMaterialCriteria criteria;
  final Map<String, String> sources;
  final Widget? feedHeader;
  final String titleQuery;
  final VoidCallback? onSignIn;
  final VoidCallback? onClearFilters, onBroaden;
  bool get isFeed => feedHeader != null;
  final void Function(BuildContext, LearningMaterial) openPlayer;
  @override
  ConsumerState<CloudMaterialResultsPage> createState() => _ResultsState();
}

class _ResultsState extends ConsumerState<CloudMaterialResultsPage> {
  final _scroll = ScrollController();
  final _selected = <String>{};
  bool _selecting = false, _onlyDownloadable = false;

  bool _current() =>
      mounted &&
      sameRetrievalAccount(widget.scope, ref.read(accountScopeProvider)) &&
      !ref.read(localResetGateProvider);
  @override
  void didUpdateWidget(covariant CloudMaterialResultsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.criteria != widget.criteria ||
        oldWidget.titleQuery != widget.titleQuery) {
      _selected.clear();
      _selecting = false;
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _download(Set<String> ids) async {
    if (!_current()) return;
    setState(() {
      _selected.clear();
      _selecting = false;
    });
    final failures = await ref
        .read(retrievalDownloadProvider.notifier)
        .download(widget.scope, ids);
    if (mounted && _current() && failures > 0) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('$failures 部教材下載失敗，請重試。')));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!sameRetrievalAccount(widget.scope, ref.watch(accountScopeProvider)) ||
        ref.watch(localResetGateProvider)) {
      return const CloudRetrievalAccountChanged();
    }
    final query = (
      ownerId: widget.scope.ownerId,
      cloudUid: widget.scope.cloudUid,
      criteria: widget.criteria,
    );
    final results = ref.watch(cloudMaterialResultsProvider(query));
    final offline = ref.watch(retrievalOfflineStatusesProvider(query));
    OfflineMaterialReadiness? readiness(LearningMaterial m) =>
        !m.hasOfflineAudio || m.cloudAudioUpdateAvailable
        ? null
        : offline.isLoading
        ? null
        : offline.value?[m.id] ?? OfflineMaterialReadiness.unknown;
    final sync = ref.watch(firebaseSyncViewModelProvider);
    final queued = ref.watch(retrievalDownloadProvider);
    final positions = {
      for (final entry
          in ref.watch(playbackHistoryProvider).value ??
              const <PlaybackHistoryEntry>[])
        if (entry.material.ownerId == widget.scope.ownerId)
          entry.material.id: entry.position.positionMs,
    };
    final needle = widget.titleQuery.trim().toLowerCase();
    final matches = (results.value ?? const <LearningMaterial>[])
        .where((m) => m.title.toLowerCase().contains(needle))
        .toList();
    bool eligible(LearningMaterial m) =>
        !queued.contains(m.id) &&
        canDownloadCloudMaterial(
          m,
          sync.downloadProgress[m.id],
          readiness: readiness(m),
        );
    final items = _onlyDownloadable
        ? matches
              .where(
                (m) =>
                    eligible(m) ||
                    queued.contains(m.id) ||
                    sync.downloadProgress[m.id] != null,
              )
              .toList()
        : matches;
    final pickable = items.where(eligible).map((m) => m.id).toSet();
    final chosen = _selected.intersection(pickable);
    final hasResults = results.hasValue;
    final downloadableFilter = FilterChip(
      label: const Text('可離線下載'),
      selected: _onlyDownloadable,
      onSelected: (value) => setState(() {
        _onlyDownloadable = value;
        _selected.clear();
      }),
    );

    return Scaffold(
      appBar: AppBar(
        title: const EditorialMasthead('ARCHIVE', '雲端教材'),
        actions: [
          if (widget.onSignIn == null)
            IconButton(
              tooltip: '重新整理教材索引',
              onPressed: sync.syncing || sync.busy
                  ? null
                  : () {
                      if (_current()) {
                        ref
                            .read(firebaseSyncViewModelProvider.notifier)
                            .refreshCatalogForRetrieval();
                      }
                    },
              icon: const Icon(Icons.refresh),
            ),
          if (hasResults && matches.isNotEmpty)
            TextButton(
              onPressed: queued.isNotEmpty
                  ? null
                  : () => setState(() {
                      _selecting = !_selecting;
                      _selected.clear();
                    }),
              child: Text(_selecting ? '完成' : '多選'),
            ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1000),
          child: CustomScrollView(
            controller: _scroll,
            slivers: [
              if (widget.feedHeader case final header?)
                SliverToBoxAdapter(child: header),
              SliverToBoxAdapter(
                child: widget.isFeed
                    ? Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                        child: Wrap(
                          spacing: 12,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              widget.onSignIn != null &&
                                      matches.isEmpty &&
                                      hasResults
                                  ? '雲端索引未連線'
                                  : hasResults
                                  ? '找到 ${matches.length} 部教材'
                                  : results.hasError
                                  ? '無法讀取教材索引'
                                  : '讀取教材索引中',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            if (hasResults) downloadableFilter,
                          ],
                        ),
                      )
                    : EditorialPageHeading(
                        eyebrow: 'AVAILABLE MATERIALS',
                        title: hasResults
                            ? '找到 ${matches.length} 部教材'
                            : results.hasError
                            ? '無法讀取教材索引'
                            : '讀取教材索引中',
                        subtitle:
                            '${widget.criteria.channelIds.map((id) => widget.sources[id] ?? id).join('、')} · ${cloudCriteriaLabel(widget.criteria)}',
                      ),
              ),
              if (widget.onSignIn == null)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: CloudCatalogNotice(sync: sync),
                  ),
                ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (!widget.isFeed)
                        TextButton.icon(
                          onPressed: () => Navigator.pop(context),
                          icon: const Icon(Icons.tune, size: 18),
                          label: const Text('修改條件'),
                        ),
                      if (hasResults && !widget.isFeed) downloadableFilter,
                      if (offline.isLoading &&
                          matches.any((m) => m.hasOfflineAudio))
                        const Text('正在檢查已快取教材'),
                      if (_onlyDownloadable && hasResults)
                        Text('顯示 ${items.length} / ${matches.length} 部'),
                      if (_selecting)
                        TextButton(
                          onPressed: pickable.isEmpty
                              ? null
                              : () => setState(() {
                                  _selected
                                    ..clear()
                                    ..addAll(pickable);
                                }),
                          child: const Text('全選可下載'),
                        ),
                      if (queued.isNotEmpty) Text('下載佇列 ${queued.length} 部'),
                    ],
                  ),
                ),
              ),
              if (!hasResults || items.isEmpty)
                SliverToBoxAdapter(
                  child: _EmptyResults(
                    loading: results.isLoading && !hasResults,
                    error: results.hasError && !hasResults,
                    filtered: _onlyDownloadable && matches.isNotEmpty,
                    verified:
                        sync.catalogVerifiedAt != null &&
                        sync.catalogRefreshIssue == null,
                    onSignIn: widget.onSignIn,
                    onRetry: () => ref.invalidate(libraryViewModelProvider),
                    onModify: widget.isFeed
                        ? widget.onClearFilters!
                        : () => Navigator.pop(context),
                    modifyLabel: widget.isFeed ? '清除來源與搜尋' : '調整日期或來源',
                    onBroaden:
                        widget.criteria.startDay == widget.criteria.endDay
                        ? (widget.isFeed
                              ? widget.onBroaden
                              : () => Navigator.pop(
                                  context,
                                  CloudMaterialPeriod.sevenDays,
                                ))
                        : null,
                    onRefresh: sync.syncing || sync.busy
                        ? null
                        : () => ref
                              .read(firebaseSyncViewModelProvider.notifier)
                              .refreshCatalogForRetrieval(),
                  ),
                ),
              if (hasResults)
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  sliver: SliverList.builder(
                    itemCount: items.length,
                    itemBuilder: (context, index) {
                      final m = items[index];
                      return CloudMaterialResultRow(
                        key: ValueKey(m.id),
                        material: m,
                        readiness: readiness(m),
                        progress: sync.downloadProgress[m.id],
                        queued: queued.contains(m.id),
                        positionMs: positions[m.id],
                        selecting: _selecting,
                        selected: chosen.contains(m.id),
                        onToggle: eligible(m)
                            ? () => setState(() {
                                if (!_selected.remove(m.id)) {
                                  _selected.add(m.id);
                                }
                              })
                            : null,
                        onPlay: () {
                          if (_current()) {
                            widget.openPlayer(context, m);
                          }
                        },
                        onDownload: eligible(m) && queued.isEmpty
                            ? () => _download({m.id})
                            : null,
                      );
                    },
                  ),
                ),
              const SliverToBoxAdapter(child: SizedBox(height: 24)),
            ],
          ),
        ),
      ),
      bottomNavigationBar: _selecting
          ? CloudRetrievalActionBar(
              child: FilledButton.icon(
                onPressed: chosen.isEmpty || queued.isNotEmpty
                    ? null
                    : () => _download(chosen),
                icon: const Icon(Icons.download),
                label: Text('下載所選 ${chosen.length} 部教材'),
              ),
            )
          : null,
    );
  }
}

final class CloudCatalogNotice extends StatelessWidget {
  const CloudCatalogNotice({super.key, required this.sync});
  final FirebaseSyncViewState sync;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final verified = sync.catalogVerifiedAt;
    final issue = sync.catalogRefreshIssue;
    final message = sync.syncing
        ? '正在同步，保留目前教材索引'
        : issue != null
        ? '索引更新失敗：$issue'
        : verified == null
        ? '本機索引 · 尚未確認最新雲端狀態'
        : '上次確認索引：${cloudTimestamp(verified)}';
    final warning = issue != null || verified == null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              warning ? Icons.info_outline : Icons.cloud_done_outlined,
              size: 20,
              color: warning
                  ? theme.colorScheme.onSurfaceVariant
                  : theme.colorScheme.primary,
            ),
            const SizedBox(width: 8),
            Expanded(child: Text(message, style: theme.textTheme.bodySmall)),
          ],
        ),
        if (issue != null && verified != null)
          Padding(
            padding: const EdgeInsets.only(left: 28, top: 4),
            child: Text(
              '上次確認：${cloudTimestamp(verified)}',
              style: theme.textTheme.bodySmall,
            ),
          ),
        if (sync.syncing)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: LinearProgressIndicator(),
          ),
      ],
    );
  }
}

final class _EmptyResults extends StatelessWidget {
  const _EmptyResults({
    required this.loading,
    required this.error,
    required this.filtered,
    required this.verified,
    required this.onRetry,
    required this.onModify,
    this.onBroaden,
    this.onRefresh,
    this.onSignIn,
    this.modifyLabel = '調整日期或來源',
  });
  final bool loading, error, filtered, verified;
  final VoidCallback onRetry, onModify;
  final String modifyLabel;
  final VoidCallback? onRefresh, onBroaden, onSignIn;
  @override
  Widget build(BuildContext context) {
    final showSignIn = onSignIn != null && !loading && !error && !filtered;
    if (showSignIn) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            Text(
              '登入後查看雲端教材',
              style: Theme.of(context).textTheme.titleMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            FilledButton.tonal(onPressed: onSignIn, child: const Text('前往登入')),
            TextButton(onPressed: onModify, child: Text(modifyLabel)),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        children: [
          if (loading)
            const CircularProgressIndicator()
          else
            Icon(error ? Icons.error_outline : Icons.search_off, size: 40),
          const SizedBox(height: 12),
          Text(
            loading
                ? '讀取本機教材索引…'
                : error
                ? '本機教材索引讀取失敗'
                : filtered
                ? '沒有可離線下載的教材'
                : verified
                ? '目前索引沒有符合條件的教材'
                : '本機索引尚未找到符合條件的教材',
            style: Theme.of(context).textTheme.titleMedium,
            textAlign: TextAlign.center,
          ),
          if (!loading) ...[
            const SizedBox(height: 8),
            Text(
              error
                  ? '請重試本機讀取。'
                  : filtered
                  ? '可關閉篩選以查看全部教材。'
                  : '請修改條件，或重新整理以確認最新雲端索引。',
              textAlign: TextAlign.center,
            ),
            if (error)
              TextButton(onPressed: onRetry, child: const Text('重試讀取')),
            if (!error && !filtered) ...[
              const SizedBox(height: 12),
              if (onBroaden != null)
                FilledButton.tonal(
                  onPressed: onBroaden,
                  child: const Text('改查近七天'),
                ),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                children: [
                  TextButton(onPressed: onModify, child: Text(modifyLabel)),
                  if (onSignIn == null)
                    TextButton(onPressed: onRefresh, child: const Text('重新整理')),
                ],
              ),
            ],
          ],
        ],
      ),
    );
  }
}

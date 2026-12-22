import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../sync/firebase_sync_view_model.dart';

import 'package:material_ui/material_ui.dart';

import '../../../core/db/account_database_providers.dart';
import '../../../core/db/account_scope.dart';
import '../../../core/design_system/editorial_tokens.dart';
import '../../../core/design_system/editorial_typography.dart';
import '../../player/recent_playback_provider.dart';
import '../cloud_material_retrieval_view_model.dart';
import '../domain/cloud_material_criteria.dart';
import '../library_view_model.dart';
import '../material_repository.dart';
import 'cloud_material_results_page.dart';
import 'cloud_material_retrieval_components.dart';

/// Direct, local-first cloud destination; the WP-34 results widget owns
/// download selection, progress, readiness and player dispatch.
final class CloudMaterialFeedPage extends ConsumerStatefulWidget {
  const CloudMaterialFeedPage({
    super.key,
    required this.scope,
    required this.openPlayer,
    this.onSignIn,
  });
  final AccountScope scope;
  final VoidCallback? onSignIn;
  final void Function(BuildContext, LearningMaterial) openPlayer;

  @override
  ConsumerState<CloudMaterialFeedPage> createState() => _FeedState();
}

class _FeedState extends ConsumerState<CloudMaterialFeedPage>
    with WidgetsBindingObserver {
  CloudMaterialPeriod _period = CloudMaterialPeriod.today;
  DateTimeRange? _custom;
  Set<String>? _selected;
  final _search = TextEditingController();
  bool _showSearch = false, _showSources = false;
  bool _visible = false;

  void _refreshVisibleFeed() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_current && _visible && widget.onSignIn == null) {
        unawaited(
          ref
              .read(firebaseSyncViewModelProvider.notifier)
              .refreshCatalogIfStale(),
        );
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = TickerMode.valuesOf(context).enabled;
    if (visible && !_visible) {
      _visible = true;
      _refreshVisibleFeed();
    } else {
      _visible = visible;
    }
  }

  bool get _current =>
      mounted &&
      sameRetrievalAccount(widget.scope, ref.read(accountScopeProvider)) &&
      !ref.read(localResetGateProvider);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      // Re-evaluate relative Taipei dates and refresh stale visible metadata.
      setState(() {});
      if (_visible) _refreshVisibleFeed();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _search.dispose();
    super.dispose();
  }

  CloudMaterialCriteria _criteria(Set<String> channels) {
    final range = _custom;
    if (_period != CloudMaterialPeriod.custom || range == null) {
      return CloudMaterialCriteria.relative(channels, _period, DateTime.now());
    }
    return CloudMaterialCriteria(
      channelIds: channels,
      startDay: DateTime.utc(
        range.start.year,
        range.start.month,
        range.start.day,
      ),
      endDay: DateTime.utc(range.end.year, range.end.month, range.end.day),
    );
  }

  Future<void> _pickDate() async {
    final day = taipeiCalendarDay(DateTime.now());
    final today = DateTime(day.year, day.month, day.day);
    final picked = await showDateRangePicker(
      context: context,
      helpText: '選擇上傳日期',
      cancelText: '取消',
      confirmText: '確定',
      saveText: '套用',
      firstDate: DateTime(2005),
      lastDate: today,
      initialDateRange: _custom ?? DateTimeRange(start: today, end: today),
    );
    if (!_current || picked == null) return;
    setState(() {
      _custom = picked;
      _period = CloudMaterialPeriod.custom;
    });
  }

  void _clearFilters() {
    setState(() {
      _selected = null;
      _search.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final scope = ref.watch(accountScopeProvider);
    final resetting = ref.watch(localResetGateProvider);
    if (!sameRetrievalAccount(widget.scope, scope) || resetting) {
      return const CloudRetrievalAccountChanged();
    }
    final items =
        ref.watch(libraryViewModelProvider).value ?? const <LearningMaterial>[];
    final sources = cloudMaterialSources(items, scope.ownerId);
    final selected =
        _selected?.intersection(sources.keys.toSet()) ?? sources.keys.toSet();
    final criteria = _criteria(selected);
    final latest = ref.watch(recentPlaybackProvider).asData?.value;
    final recent = latest?.material.isPlatform == true ? latest : null;
    return CloudMaterialResultsPage(
      scope: scope,
      criteria: criteria,
      sources: sources,
      openPlayer: widget.openPlayer,
      onSignIn: widget.onSignIn,
      titleQuery: _search.text,
      onClearFilters: _clearFilters,
      onBroaden: () => setState(() => _period = CloudMaterialPeriod.sevenDays),
      feedHeader: _FeedHeader(
        criteria: criteria,
        period: _period,
        sources: sources,
        selected: selected,
        search: _search,
        showSearch: _showSearch,
        showSources: _showSources,
        recent: recent?.material.ownerId == scope.ownerId ? recent : null,
        onContinue: recent == null
            ? null
            : () {
                if (_current && recent.material.ownerId == scope.ownerId) {
                  widget.openPlayer(context, recent.material);
                }
              },
        onPeriod: (period) {
          if (period == CloudMaterialPeriod.custom) {
            _pickDate();
          } else {
            setState(() => _period = period);
          }
        },
        onSource: (id) => setState(() {
          final next = {...selected};
          if (!next.remove(id)) next.add(id);
          _selected = next.containsAll(sources.keys) ? null : next;
        }),
        onAllSources: () => setState(() {
          _selected = selected.containsAll(sources.keys) ? <String>{} : null;
        }),
        onSearch: () => setState(() {}),
        onClearSearch: () => setState(_search.clear),
        onToggleSearch: () => setState(() => _showSearch = !_showSearch),
        onToggleSources: () => setState(() => _showSources = !_showSources),
      ),
    );
  }
}

class _FeedHeader extends StatelessWidget {
  const _FeedHeader({
    required this.criteria,
    required this.period,
    required this.sources,
    required this.selected,
    required this.search,
    required this.showSearch,
    required this.showSources,
    required this.recent,
    required this.onContinue,
    required this.onPeriod,
    required this.onSource,
    required this.onAllSources,
    required this.onSearch,
    required this.onClearSearch,
    required this.onToggleSearch,
    required this.onToggleSources,
  });
  final CloudMaterialCriteria criteria;
  final CloudMaterialPeriod period;
  final Map<String, String> sources;
  final Set<String> selected;
  final TextEditingController search;
  final bool showSearch, showSources;
  final RecentPlayback? recent;
  final VoidCallback? onContinue;
  final ValueChanged<CloudMaterialPeriod> onPeriod;
  final ValueChanged<String> onSource;
  final VoidCallback onAllSources,
      onSearch,
      onClearSearch,
      onToggleSearch,
      onToggleSources;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    final c = EditorialColors.of(context);
    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= 700;
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'SHARED ARCHIVE',
                style: theme.labelSmall?.copyWith(
                  color: c.primary,
                  letterSpacing: 1.1,
                ),
              ),
              Semantics(
                header: true,
                child: Text(
                  '共用雲端教材',
                  style: wide ? theme.headlineMedium : theme.headlineSmall,
                ),
              ),
              if (recent case final resume?)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: _ResumeCard(recent: resume, onContinue: onContinue),
                ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(child: Text('依日期與頻道瀏覽', style: theme.titleLarge)),
                  if (!wide)
                    IconButton(
                      tooltip: '自訂日期',
                      isSelected: period == CloudMaterialPeriod.custom,
                      onPressed: () => onPeriod(CloudMaterialPeriod.custom),
                      icon: const Icon(Icons.date_range_outlined),
                      selectedIcon: Icon(Icons.date_range, color: c.primary),
                    ),
                  if (!wide)
                    IconButton(
                      tooltip: showSearch ? '收合搜尋' : '搜尋教材',
                      onPressed: onToggleSearch,
                      icon: Icon(showSearch ? Icons.close : Icons.search),
                    ),
                ],
              ),
              if (wide || showSearch || search.text.isNotEmpty)
                TextField(
                  controller: search,
                  onChanged: (_) => onSearch(),
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search),
                    hintText: '搜尋教材標題',
                    suffixIcon: search.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: '清除搜尋',
                            onPressed: onClearSearch,
                            icon: const Icon(Icons.close),
                          ),
                  ),
                ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final (value, label) in [
                    (CloudMaterialPeriod.today, '本日'),
                    (CloudMaterialPeriod.yesterday, '昨日'),
                    (CloudMaterialPeriod.threeDays, '近三天'),
                    (CloudMaterialPeriod.sevenDays, '近七天'),
                    if (wide) (CloudMaterialPeriod.custom, '自訂日期'),
                  ])
                    ChoiceChip(
                      label: Text(label),
                      selected: period == value,
                      onSelected: (_) => onPeriod(value),
                    ),
                ],
              ),
              if (!wide)
                Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    TextButton.icon(
                      onPressed: onToggleSources,
                      icon: Icon(showSources ? Icons.expand_less : Icons.tune),
                      label: Text(
                        selected.length == sources.length
                            ? '來源 · 全部 ${sources.length} 個'
                            : '來源 · 已選 ${selected.length} 個',
                      ),
                    ),
                    Text(cloudCriteriaLabel(criteria), style: theme.bodySmall),
                  ],
                ),
              if (wide || showSources)
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    FilterChip(
                      label: const Text('全部來源'),
                      selected: selected.containsAll(sources.keys),
                      onSelected: (_) => onAllSources(),
                    ),
                    for (final entry in sources.entries)
                      FilterChip(
                        label: Text(entry.value),
                        selected: selected.contains(entry.key),
                        onSelected: (_) => onSource(entry.key),
                      ),
                  ],
                ),
              const SizedBox(height: 4),
              if (wide)
                Text(cloudCriteriaLabel(criteria), style: theme.bodySmall),
            ],
          ),
        );
      },
    );
  }
}

class _ResumeCard extends StatelessWidget {
  const _ResumeCard({required this.recent, required this.onContinue});
  final RecentPlayback recent;
  final VoidCallback? onContinue;

  @override
  Widget build(BuildContext context) {
    final c = EditorialColors.of(context), t = Theme.of(context).textTheme;
    final seconds = recent.positionMs ~/ 1000;
    final duration = recent.material.durationMs;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.activeSubtitle,
        borderRadius: BorderRadius.circular(EditorialRadius.medium),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'CONTINUE LEARNING',
              style: t.labelSmall?.copyWith(
                color: c.primary,
                letterSpacing: 1.1,
              ),
            ),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        recent.material.title,
                        style: EditorialTypography.english(context, size: 18),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        '上次進度 ${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}',
                        style: t.bodySmall,
                      ),
                    ],
                  ),
                ),
                IconButton.filled(
                  tooltip: '繼續上次學習',
                  style: IconButton.styleFrom(
                    backgroundColor: c.primary,
                    foregroundColor: c.onPrimary,
                  ),
                  onPressed: onContinue,
                  icon: Icon(Icons.play_arrow, color: c.onPrimary),
                ),
              ],
            ),
            if (duration != null && duration > 0)
              LinearProgressIndicator(
                value: (recent.positionMs / duration).clamp(0.0, 1.0),
              ),
          ],
        ),
      ),
    );
  }
}

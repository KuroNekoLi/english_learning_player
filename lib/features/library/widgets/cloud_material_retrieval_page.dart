import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/db/account_database_providers.dart';
import '../../../core/db/account_scope.dart';
import '../../../core/design_system/editorial_components.dart';
import '../../../core/design_system/editorial_tokens.dart';
import '../../sync/firebase_sync_view_model.dart';
import '../cloud_material_retrieval_view_model.dart';
import '../domain/cloud_material_criteria.dart';
import '../library_view_model.dart';
import '../material_repository.dart';
import 'cloud_material_results_page.dart';
import 'cloud_material_retrieval_components.dart';

/// Shared native/web entry; use current library heading rather than new tabs.
final class CloudMaterialLibraryEntry extends StatelessWidget {
  const CloudMaterialLibraryEntry({super.key, required this.onOpen});
  final VoidCallback onOpen;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
    child: Card(
      child: ListTile(
        leading: const Icon(Icons.cloud_outlined),
        title: const Text('取得雲端教材'),
        subtitle: const Text('依新聞來源與影片上傳日期查詢'),
        trailing: const Icon(Icons.chevron_right),
        onTap: onOpen,
      ),
    ),
  );
}

final class CloudMaterialCriteriaPage extends ConsumerStatefulWidget {
  const CloudMaterialCriteriaPage({
    super.key,
    required this.scope,
    required this.openPlayer,
  });
  final AccountScope scope;
  final void Function(BuildContext, LearningMaterial) openPlayer;
  @override
  ConsumerState<CloudMaterialCriteriaPage> createState() => _CriteriaState();
}

class _CriteriaState extends ConsumerState<CloudMaterialCriteriaPage> {
  // Known channels plus any additional catalog sources.
  final selected = <String>{bbcNewsChannelId};
  CloudMaterialPeriod period = CloudMaterialPeriod.today;
  DateTimeRange? custom;

  CloudMaterialCriteria _criteria(DateTime now) {
    if (period != CloudMaterialPeriod.custom || custom == null) {
      return CloudMaterialCriteria.relative(selected, period, now);
    }
    final r = custom!;
    return CloudMaterialCriteria(
      channelIds: selected,
      startDay: DateTime.utc(r.start.year, r.start.month, r.start.day),
      endDay: DateTime.utc(r.end.year, r.end.month, r.end.day),
    );
  }

  Future<void> _pickDate() async {
    final day = taipeiCalendarDay(DateTime.now());
    final today = DateTime(day.year, day.month, day.day);
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2005),
      lastDate: today,
      initialDateRange: custom ?? DateTimeRange(start: today, end: today),
    );
    if (!mounted || picked == null) return;
    if (!sameRetrievalAccount(widget.scope, ref.read(accountScopeProvider))) {
      return;
    }
    setState(() {
      custom = picked;
      period = CloudMaterialPeriod.custom;
    });
  }

  Future<void> _search(Map<String, String> sources) async {
    if (!sameRetrievalAccount(widget.scope, ref.read(accountScopeProvider)) ||
        ref.read(localResetGateProvider)) {
      return;
    }
    final requested = _criteria(DateTime.now());
    final criteria = CloudMaterialCriteria(
      channelIds: requested.channelIds.intersection(sources.keys.toSet()),
      startDay: requested.startDay,
      endDay: requested.endDay,
    );
    final next = await Navigator.of(context).push<CloudMaterialPeriod>(
      MaterialPageRoute<CloudMaterialPeriod>(
        settings: const RouteSettings(name: '/cloud-materials/results'),
        builder: (_) => CloudMaterialResultsPage(
          scope: widget.scope,
          criteria: criteria,
          sources: Map.unmodifiable(sources),
          openPlayer: widget.openPlayer,
        ),
      ),
    );
    if (!mounted ||
        next == null ||
        !sameRetrievalAccount(widget.scope, ref.read(accountScopeProvider))) {
      return;
    }
    setState(() => period = next);
    await _search(sources);
  }

  @override
  Widget build(BuildContext context) {
    if (!sameRetrievalAccount(widget.scope, ref.watch(accountScopeProvider)) ||
        ref.watch(localResetGateProvider)) {
      return const CloudRetrievalAccountChanged();
    }
    final library = ref.watch(libraryViewModelProvider);
    final sync = ref.watch(firebaseSyncViewModelProvider);
    final sources = cloudMaterialSources(
      library.value ?? const [],
      widget.scope.ownerId,
    );
    final criteria = _criteria(DateTime.now());
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('取得雲端教材'),
        actions: [
          IconButton(
            tooltip: '重新整理教材索引',
            onPressed: sync.syncing || sync.busy
                ? null
                : () => ref
                      .read(firebaseSyncViewModelProvider.notifier)
                      .refreshCatalogForRetrieval(),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: ListView(
            padding: const EdgeInsets.only(bottom: 24),
            children: [
              const EditorialPageHeading(
                eyebrow: 'CLOUD LIBRARY',
                title: '找到今天的學習內容',
                subtitle: '從已製作完成的新聞教材中選擇學習內容。',
              ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('新聞來源', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 4),
                    Text('可選多個來源', style: theme.textTheme.bodySmall),
                    const SizedBox(height: 12),
                    SourceChoices(
                      sources: sources,
                      selected: selected,
                      onToggle: (id) => setState(() {
                        if (!selected.remove(id)) {
                          selected.add(id);
                        }
                      }),
                    ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        onPressed: () => setState(() {
                          if (selected.containsAll(sources.keys)) {
                            selected.clear();
                          } else {
                            selected.addAll(sources.keys);
                          }
                        }),
                        child: Text(
                          selected.containsAll(sources.keys) ? '清除全部' : '選擇全部',
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text('影片上傳日期', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 4),
                    Text(
                      '台灣時間（UTC+8） · 不是教材製作日期',
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final (value, label) in [
                          (CloudMaterialPeriod.today, '本日'),
                          (CloudMaterialPeriod.yesterday, '昨日'),
                          (CloudMaterialPeriod.threeDays, '近三天'),
                          (CloudMaterialPeriod.sevenDays, '近七天'),
                          (CloudMaterialPeriod.custom, '自訂日期'),
                        ])
                          ChoiceChip(
                            label: Text(label),
                            selected: period == value,
                            onSelected: (_) {
                              if (value == CloudMaterialPeriod.custom) {
                                _pickDate();
                              } else {
                                setState(() => period = value);
                              }
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      cloudCriteriaLabel(criteria),
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 24),
                    const Text('查詢使用本機教材索引，不會自動下載。可手動重新整理以確認最新教材。'),
                    if (sync.syncing) const LinearProgressIndicator(),
                    if (sync.catalogRefreshIssue != null)
                      Text(
                        sync.catalogRefreshIssue!,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      bottomNavigationBar: CloudRetrievalActionBar(
        child: FilledButton.icon(
          onPressed: selected.intersection(sources.keys.toSet()).isEmpty
              ? null
              : () => _search(sources),
          icon: const Icon(Icons.search),
          label: const Text('查詢可用教材'),
        ),
      ),
    );
  }
}

final class SourceChoices extends StatelessWidget {
  const SourceChoices({
    super.key,
    required this.sources,
    required this.selected,
    required this.onToggle,
  });
  final Map<String, String> sources;
  final Set<String> selected;
  final ValueChanged<String> onToggle;
  @override
  Widget build(BuildContext context) {
    final c = EditorialColors.of(context);
    return LayoutBuilder(
      builder: (context, box) {
        final n = box.maxWidth >= 330 ? 2 : 1;
        return Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final entry in sources.entries)
              SizedBox(
                width: (box.maxWidth - (n - 1) * 8) / n,
                child: Semantics(
                  selected: selected.contains(entry.key),
                  child: OutlinedButton(
                    onPressed: () => onToggle(entry.key),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(48, 56),
                      padding: const EdgeInsets.all(12),
                      foregroundColor: c.textPrimary,
                      backgroundColor: selected.contains(entry.key)
                          ? c.activeSubtitle
                          : c.surface,
                      side: BorderSide(
                        color: selected.contains(entry.key)
                            ? c.primary
                            : c.controlOutline,
                      ),
                    ),
                    child: Row(
                      children: [
                        Expanded(child: Text(entry.value)),
                        const SizedBox(width: 8),
                        Icon(
                          selected.contains(entry.key)
                              ? Icons.check_circle
                              : Icons.circle_outlined,
                          size: 18,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

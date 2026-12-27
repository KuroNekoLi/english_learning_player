// Isolated WP-34 design prototype. No production imports, network or storage writes.
import 'package:material_ui/material_ui.dart';
import 'package:english_learning_player/core/design_system/editorial_components.dart';
import 'package:english_learning_player/core/design_system/editorial_theme.dart';
import 'package:english_learning_player/core/design_system/editorial_tokens.dart';
import 'package:english_learning_player/core/design_system/editorial_typography.dart';
import 'package:english_learning_player/features/library/domain/publication_filter.dart';
import 'package:english_learning_player/features/library/domain/material_repository.dart';

void main() => runApp(const RetrievalPreviewApp());

const channels = {
  'bbc': 'BBC News',
  'bloomberg': 'Bloomberg',
  'wsj': 'WSJ',
  'cnn': 'CNN',
};
const fixtureOwner = 'preview';
final fixtureNow = DateTime.utc(2026, 12, 8, 22, 41);

enum Period { today, yesterday, three, seven, custom }

enum Transfer { remote, audioCached, downloading, failed, complete }

enum CatalogState { ready, stale, failed, unavailable }

final class Criteria {
  Criteria(Set<String> channels, this.start, this.end)
    : sources = Set.unmodifiable(channels);
  final Set<String> sources;
  final DateTime start, end;
  String get label =>
      start == end ? dayText(start) : '${dayText(start)} – ${dayText(end)}';
  List<LearningMaterial> apply(List<LearningMaterial> materials) {
    final lower = start.subtract(const Duration(hours: 8));
    final upper = end.add(const Duration(hours: 16));
    return PublicationFilter(
      start: lower,
      endExclusive: upper,
      sort: PublicationSort.newest,
    ).apply(
      materials.where(
        (m) =>
            m.ownerId == fixtureOwner &&
            m.status == MaterialStatus.cloudReady &&
            sources.contains(m.sourceChannelId),
      ),
      fixtureNow,
    );
  }
}

DateTime taipeiDay(DateTime utc) {
  final t = utc.toUtc().add(const Duration(hours: 8));
  return DateTime.utc(t.year, t.month, t.day);
}

String dayText(DateTime d) => '${d.month}/${d.day}';
String stampText(DateTime? utc, bool estimated) {
  if (utc == null) return '上傳日期不明';
  final t = utc.toUtc().add(const Duration(hours: 8));
  return '${estimated ? '約 ' : ''}${dayText(t)} ${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
}

LearningMaterial fixture(
  String id,
  String source,
  String title,
  int minutes,
  DateTime? date, {
  MaterialStatus status = MaterialStatus.cloudReady,
}) => LearningMaterial(
  id: id,
  ownerId: fixtureOwner,
  title: title,
  audioAssetId: id,
  status: status,
  createdAt: fixtureNow,
  publishedAt: date,
  publishedAtPrecision: 'estimated',
  sourceChannelId: source,
  sourceChannelName: channels[source],
  durationMs: minutes * 60000,
  hasOfflineAudio: false,
  subtitleTracks: const [
    MaterialSubtitleTrackSummary(
      languageTag: 'en',
      sourceName: 'fixture-en',
      isSelected: true,
    ),
    MaterialSubtitleTrackSummary(
      languageTag: 'zh-TW',
      sourceName: 'fixture-zh',
      isSelected: true,
    ),
  ],
);
final fixtures = [
  fixture(
    'a',
    'bbc',
    'How cities are adapting to extreme weather',
    8,
    DateTime.utc(2026, 12, 8, 22, 10),
  ),
  fixture(
    'b',
    'bbc',
    'Why the global economy is changing',
    5,
    DateTime.utc(2026, 12, 8, 21, 10),
  ),
  fixture(
    'c',
    'bbc',
    'Inside the next generation of clean energy',
    12,
    DateTime.utc(2026, 12, 8, 20, 45),
  ),
  fixture(
    'd',
    'bbc',
    'What makes a healthy night of sleep?',
    6,
    DateTime.utc(2026, 12, 8, 19, 30),
  ),
  fixture(
    'e',
    'bloomberg',
    'The future of work in an AI economy',
    9,
    DateTime.utc(2026, 12, 8, 18, 40),
  ),
  fixture(
    'f',
    'wsj',
    'Why global shipping routes matter',
    7,
    DateTime.utc(2026, 12, 8, 17, 50),
  ),
  fixture(
    'g',
    'cnn',
    'A closer look at life in a changing climate',
    4,
    DateTime.utc(2026, 12, 8, 17, 20),
  ),
  fixture(
    'old',
    'bbc',
    'The changing role of urban transport',
    7,
    DateTime.utc(2026, 12, 7, 18),
  ),
  fixture(
    'older',
    'bbc',
    'How scientists study the ocean',
    9,
    DateTime.utc(2026, 12, 5, 18),
  ),
  fixture(
    'unknown',
    'bbc',
    'A report without a known publication date',
    8,
    null,
  ),
  fixture(
    'local',
    'bbc',
    'Local-only imported audio',
    6,
    DateTime.utc(2026, 12, 8, 20),
    status: MaterialStatus.localReady,
  ),
];

final class PreviewStore extends ChangeNotifier {
  final transfers = <String, Transfer>{
    'b': Transfer.complete,
    'c': Transfer.audioCached,
    'd': Transfer.failed,
  };
  final resume = <String, int>{'b': 124000};
  CatalogState catalog = CatalogState.ready;
  DateTime? verifiedAt = DateTime.utc(2026, 12, 8, 22, 35);
  bool refreshing = false;
  Transfer transfer(String id) => transfers[id] ?? Transfer.remote;
  bool downloadable(String id) =>
      ![Transfer.complete, Transfer.downloading].contains(transfer(id));
  void changeCatalog(CatalogState value) {
    catalog = value;
    if (value == CatalogState.unavailable) verifiedAt = null;
    notifyListeners();
  }

  Future<void> refresh() async {
    if (refreshing) return;
    refreshing = true;
    notifyListeners();
    await Future<void>.delayed(const Duration(milliseconds: 450));
    // Failure is deliberately retained until the test fixture is changed.
    if (catalog != CatalogState.failed) {
      catalog = CatalogState.ready;
      verifiedAt = fixtureNow;
    }
    refreshing = false;
    notifyListeners();
  }

  Future<void> download(String id) async {
    if (!downloadable(id)) return;
    transfers[id] = Transfer.downloading;
    notifyListeners();
    await Future<void>.delayed(const Duration(milliseconds: 650));
    transfers[id] = Transfer.complete;
    notifyListeners();
  }
}

class RetrievalPreviewApp extends StatefulWidget {
  const RetrievalPreviewApp({super.key});
  @override
  State<RetrievalPreviewApp> createState() => _AppState();
}

class _AppState extends State<RetrievalPreviewApp> {
  final store = PreviewStore();
  bool dark = false;
  @override
  void dispose() {
    store.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: EditorialTheme.light,
    darkTheme: EditorialTheme.dark,
    themeMode: dark ? ThemeMode.dark : ThemeMode.light,
    home: LibraryPreview(
      store: store,
      onTheme: () => setState(() => dark = !dark),
    ),
  );
}

class LibraryPreview extends StatelessWidget {
  const LibraryPreview({super.key, required this.store, required this.onTheme});
  final PreviewStore store;
  final VoidCallback onTheme;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('教材庫'),
      actions: [
        IconButton(
          onPressed: onTheme,
          tooltip: '切換明暗主題',
          icon: const Icon(Icons.contrast),
        ),
      ],
    ),
    body: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 900),
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const EditorialPageHeading(
              eyebrow: 'LISTENING LIBRARY',
              title: '我的教材',
              subtitle: '導頁設計原型 · 以下為合成資料',
            ),
            Card(
              child: ListTile(
                leading: const Icon(Icons.cloud_outlined),
                title: const Text('取得雲端教材'),
                subtitle: const Text('依新聞來源與上傳日期查詢既有教材'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    settings: const RouteSettings(name: '/cloud-materials'),
                    builder: (_) => CriteriaPage(store: store),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            const ListTile(
              leading: Icon(Icons.folder_outlined),
              title: Text('英文學習'),
              subtitle: Text('既有資料夾入口（示意）'),
            ),
            const Divider(),
            const ListTile(
              leading: Icon(Icons.headphones_outlined),
              title: Text('已下載的教材（示意）'),
            ),
          ],
        ),
      ),
    ),
  );
}

class CriteriaPage extends StatefulWidget {
  const CriteriaPage({super.key, required this.store});
  final PreviewStore store;
  @override
  State<CriteriaPage> createState() => _CriteriaState();
}

class _CriteriaState extends State<CriteriaPage> {
  final selected = <String>{'bbc'};
  Period period = Period.today;
  DateTimeRange? custom;
  DateTime get today => taipeiDay(fixtureNow);
  DateTime get start => switch (period) {
    Period.today => today,
    Period.yesterday => today.subtract(const Duration(days: 1)),
    Period.three => today.subtract(const Duration(days: 2)),
    Period.seven => today.subtract(const Duration(days: 6)),
    Period.custom => DateTime.utc(
      custom!.start.year,
      custom!.start.month,
      custom!.start.day,
    ),
  };
  DateTime get end => switch (period) {
    Period.yesterday => start,
    Period.custom => DateTime.utc(
      custom!.end.year,
      custom!.end.month,
      custom!.end.day,
    ),
    _ => today,
  };
  Future<void> chooseCustom() async {
    final local = DateTime(today.year, today.month, today.day);
    final r = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2005),
      lastDate: local,
      initialDateRange: custom ?? DateTimeRange(start: local, end: local),
    );
    if (mounted && r != null) {
      setState(() {
        custom = r;
        period = Period.custom;
      });
    }
  }

  void search() {
    final criteria = Criteria(selected, start, end);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        settings: const RouteSettings(name: '/cloud-materials/results'),
        builder: (_) => ResultsPage(store: widget.store, criteria: criteria),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = EditorialColors.of(context);
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('取得雲端教材')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: ListView(
            padding: const EdgeInsets.only(bottom: 24),
            children: [
              const EditorialPageHeading(
                eyebrow: 'CLOUD LIBRARY',
                title: '找到今天的學習內容',
                subtitle: '只查詢已製作完成的教材，不會建立製作任務。',
              ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('新聞來源', style: t.titleMedium),
                    const SizedBox(height: 4),
                    Text('可選多個來源', style: t.bodySmall),
                    const SizedBox(height: 12),
                    LayoutBuilder(
                      builder: (context, box) {
                        final n = box.maxWidth >= 330 ? 2 : 1;
                        return Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final entry in channels.entries)
                              SizedBox(
                                width: (box.maxWidth - (n - 1) * 8) / n,
                                child: Semantics(
                                  selected: selected.contains(entry.key),
                                  child: OutlinedButton(
                                    style: OutlinedButton.styleFrom(
                                      minimumSize: const Size(48, 56),
                                      padding: const EdgeInsets.all(12),
                                      foregroundColor: c.textPrimary,
                                      backgroundColor:
                                          selected.contains(entry.key)
                                          ? c.activeSubtitle
                                          : c.surface,
                                      side: BorderSide(
                                        color: selected.contains(entry.key)
                                            ? c.primary
                                            : c.controlOutline,
                                      ),
                                    ),
                                    onPressed: () => setState(() {
                                      if (!selected.remove(entry.key)) {
                                        selected.add(entry.key);
                                      }
                                    }),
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
                    ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        onPressed: () => setState(() {
                          if (selected.length == channels.length) {
                            selected.clear();
                          } else {
                            selected.addAll(channels.keys);
                          }
                        }),
                        child: Text(
                          selected.length == channels.length ? '清除全部' : '選擇全部',
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text('影片上傳日期', style: t.titleMedium),
                    const SizedBox(height: 4),
                    Text('台灣時間（UTC+8） · 不是教材製作日期', style: t.bodySmall),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final (value, label) in [
                          (Period.today, '本日'),
                          (Period.yesterday, '昨日'),
                          (Period.three, '近三天'),
                          (Period.seven, '近七天'),
                          (Period.custom, '自訂日期'),
                        ])
                          ChoiceChip(
                            label: Text(label),
                            selected: period == value,
                            onSelected: (_) {
                              if (value == Period.custom) {
                                chooseCustom();
                              } else {
                                setState(() => period = value);
                              }
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '${Criteria(selected, start, end).label}（台灣日期）',
                      style: t.bodySmall,
                    ),
                    const SizedBox(height: 24),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.info_outline,
                          size: 20,
                          color: c.textSecondary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '查詢使用目前裝置的雲端教材索引。只有開啟或下載教材時才取得所需資源。',
                            style: t.bodySmall,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      bottomNavigationBar: ActionBar(
        child: FilledButton.icon(
          onPressed: selected.isEmpty ? null : search,
          icon: const Icon(Icons.search),
          label: const Text('查詢可用教材'),
        ),
      ),
    );
  }
}

class ActionBar extends StatelessWidget {
  const ActionBar({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: Container(
      decoration: BoxDecoration(
        color: EditorialColors.of(context).surface,
        border: Border(
          top: BorderSide(color: EditorialColors.of(context).divider),
        ),
      ),
      padding: const EdgeInsets.all(16),
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 868),
          child: SizedBox(width: double.infinity, child: child),
        ),
      ),
    ),
  );
}

class ResultsPage extends StatefulWidget {
  const ResultsPage({super.key, required this.store, required this.criteria});
  final PreviewStore store;
  final Criteria criteria;
  @override
  State<ResultsPage> createState() => _ResultsState();
}

class _ResultsState extends State<ResultsPage> {
  final selected = <String>{};
  final scroll = ScrollController();
  bool selecting = false, onlyRemote = false;
  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  List<LearningMaterial> get matches => widget.criteria.apply(fixtures);
  List<LearningMaterial> get visible => matches
      .where(
        (m) => !onlyRemote || widget.store.transfer(m.id) != Transfer.complete,
      )
      .toList();
  void play(LearningMaterial m) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      settings: RouteSettings(name: '/player/${m.id}'),
      builder: (_) => PlayerPreview(material: m, store: widget.store),
    ),
  );
  Future<void> batch() async {
    final ids = visible
        .where(
          (m) => selected.contains(m.id) && widget.store.downloadable(m.id),
        )
        .map((m) => m.id)
        .toList();
    setState(() {
      selected.clear();
      selecting = false;
    });
    for (final id in ids) {
      await widget.store.download(id);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.store,
    builder: (context, _) {
      final store = widget.store;
      final items = visible;
      final known = store.catalog != CatalogState.unavailable;
      final pickable = items
          .where((m) => store.downloadable(m.id))
          .map((m) => m.id)
          .toSet();
      final chosen = selected.intersection(pickable);
      return Scaffold(
        appBar: AppBar(
          title: const Text('雲端教材'),
          actions: [
            IconButton(
              tooltip: '重新整理教材索引',
              onPressed: store.refreshing ? null : store.refresh,
              icon: const Icon(Icons.refresh),
            ),
            PopupMenuButton<CatalogState>(
              tooltip: '原型：切換模擬索引狀態',
              icon: const Icon(Icons.science_outlined),
              onSelected: store.changeCatalog,
              itemBuilder: (_) => [
                for (final (value, label) in [
                  (CatalogState.ready, '模擬：已更新'),
                  (CatalogState.stale, '模擬：舊索引'),
                  (CatalogState.failed, '模擬：更新失敗'),
                  (CatalogState.unavailable, '模擬：無索引'),
                ])
                  PopupMenuItem(value: value, child: Text(label)),
              ],
            ),
            if (known)
              TextButton(
                onPressed: () => setState(() {
                  selecting = !selecting;
                  selected.clear();
                }),
                child: Text(selecting ? '完成' : '多選'),
              ),
          ],
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1000),
            child: CustomScrollView(
              controller: scroll,
              slivers: [
                SliverToBoxAdapter(
                  child: EditorialPageHeading(
                    eyebrow: 'AVAILABLE MATERIALS',
                    title: known ? '找到 ${matches.length} 部教材' : '尚未取得教材索引',
                    subtitle:
                        '${widget.criteria.sources.map((id) => channels[id]).join('、')} · ${widget.criteria.label} · 台灣時間',
                  ),
                ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: CatalogNotice(store: store),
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
                        TextButton.icon(
                          onPressed: () => Navigator.pop(context),
                          icon: const Icon(Icons.tune, size: 18),
                          label: const Text('修改條件'),
                        ),
                        if (known)
                          FilterChip(
                            label: const Text('未完整下載'),
                            selected: onlyRemote,
                            onSelected: (v) => setState(() {
                              onlyRemote = v;
                              selected.clear();
                            }),
                          ),
                        if (onlyRemote && known)
                          Text('顯示 ${items.length} / ${matches.length} 部'),
                        if (selecting)
                          TextButton(
                            onPressed: pickable.isEmpty
                                ? null
                                : () => setState(() {
                                    selected
                                      ..clear()
                                      ..addAll(pickable);
                                  }),
                            child: const Text('全選可下載'),
                          ),
                      ],
                    ),
                  ),
                ),
                if (!known || items.isEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Column(
                        children: [
                          Icon(
                            known ? Icons.search_off : Icons.cloud_off,
                            size: 40,
                          ),
                          const SizedBox(height: 12),
                          Text(
                            !known
                                ? '請先更新教材索引'
                                : matches.isEmpty
                                ? '目前索引沒有符合條件的教材'
                                : '沒有未完整下載的教材',
                            style: Theme.of(context).textTheme.titleMedium,
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 8),
                          Text(
                            !known
                                ? '離線或尚未同步時，不代表雲端沒有教材。'
                                : '可調整日期、新聞來源，或重新整理索引。',
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ),
                    ),
                  ),
                if (known)
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    sliver: SliverList.builder(
                      itemCount: items.length,
                      itemBuilder: (context, i) {
                        final m = items[i];
                        return MaterialRow(
                          material: m,
                          store: store,
                          selecting: selecting,
                          selected: chosen.contains(m.id),
                          onToggle: pickable.contains(m.id)
                              ? () => setState(() {
                                  if (!selected.remove(m.id)) {
                                    selected.add(m.id);
                                  }
                                })
                              : null,
                          onPlay: () => play(m),
                          onDownload: () => store.download(m.id),
                        );
                      },
                    ),
                  ),
                const SliverToBoxAdapter(child: SizedBox(height: 24)),
              ],
            ),
          ),
        ),
        bottomNavigationBar: selecting
            ? ActionBar(
                child: FilledButton.icon(
                  onPressed: chosen.isEmpty ? null : batch,
                  icon: const Icon(Icons.download),
                  label: Text('下載所選 ${chosen.length} 部教材'),
                ),
              )
            : null,
      );
    },
  );
}

class CatalogNotice extends StatelessWidget {
  const CatalogNotice({super.key, required this.store});
  final PreviewStore store;
  @override
  Widget build(BuildContext context) {
    final c = EditorialColors.of(context);
    final t = Theme.of(context).textTheme;
    final status = switch (store.catalog) {
      CatalogState.ready => '索引已更新',
      CatalogState.stale => '顯示上次同步的教材，可能不是最新',
      CatalogState.failed => '更新失敗，仍顯示上次同步的教材',
      CatalogState.unavailable => '尚未同步，無法確認可用教材',
    };
    final normal = store.catalog == CatalogState.ready && !store.refreshing;
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              normal ? Icons.cloud_done_outlined : Icons.info_outline,
              size: 20,
              color: c.textSecondary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                store.refreshing
                    ? '正在更新索引…'
                    : normal
                    ? '$status · ${store.verifiedAt == null ? '更新時間不明' : stampText(store.verifiedAt, false)}（模擬）'
                    : status,
                style: normal ? t.bodySmall : t.bodyMedium,
              ),
            ),
          ],
        ),
        if (!normal && store.verifiedAt != null)
          Padding(
            padding: const EdgeInsets.only(left: 28, top: 4),
            child: Text(
              '上次更新：${stampText(store.verifiedAt, false)}（模擬）',
              style: t.bodySmall,
            ),
          ),
        if (store.refreshing)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: LinearProgressIndicator(),
          ),
      ],
    );
    if (normal) return content;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.surface,
        border: Border.all(color: c.divider),
        borderRadius: BorderRadius.circular(EditorialRadius.medium),
      ),
      child: Padding(padding: const EdgeInsets.all(12), child: content),
    );
  }
}

class MaterialRow extends StatelessWidget {
  const MaterialRow({
    super.key,
    required this.material,
    required this.store,
    required this.selecting,
    required this.selected,
    required this.onToggle,
    required this.onPlay,
    required this.onDownload,
  });
  final LearningMaterial material;
  final PreviewStore store;
  final bool selecting, selected;
  final VoidCallback? onToggle;
  final VoidCallback onPlay, onDownload;
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final c = EditorialColors.of(context);
    final state = store.transfer(material.id);
    final status = switch (state) {
      Transfer.remote => '雲端可用',
      Transfer.audioCached => '音訊已快取 · 教材待補齊',
      Transfer.downloading => '下載中',
      Transfer.failed => '下載失敗 · 可重試',
      Transfer.complete => '已完整下載',
    };
    final icon = switch (state) {
      Transfer.remote => Icons.cloud_outlined,
      Transfer.audioCached => Icons.headphones_outlined,
      Transfer.downloading => Icons.downloading,
      Transfer.failed => Icons.error_outline,
      Transfer.complete => Icons.check_circle_outline,
    };
    final actions = Wrap(
      spacing: 4,
      children: [
        TextButton.icon(
          onPressed: onPlay,
          icon: const Icon(Icons.play_arrow, size: 20),
          label: Text(store.resume.containsKey(material.id) ? '繼續學習' : '開始學習'),
        ),
        if (store.downloadable(material.id))
          TextButton.icon(
            onPressed: onDownload,
            icon: const Icon(Icons.download, size: 20),
            label: Text(state == Transfer.failed ? '重試下載' : '離線下載'),
          ),
      ],
    );
    return LayoutBuilder(
      builder: (context, box) {
        final wide =
            box.maxWidth >= 700 &&
            MediaQuery.textScalerOf(context).scale(14) <= 18.2;
        final details = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${material.sourceChannelName} · ${stampText(material.publishedAt, material.publishedAtPrecision == 'estimated')}',
              style: t.bodySmall,
            ),
            const SizedBox(height: 4),
            Text(
              material.title,
              style: EditorialTypography.english(
                context,
                size: 19,
                height: 1.3,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '${(material.durationMs ?? 0) ~/ 60000} 分鐘 · 雙語字幕',
              style: t.bodySmall,
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Icon(
                  icon,
                  size: 18,
                  color: state == Transfer.failed ? c.error : c.primary,
                ),
                Text(
                  status,
                  style: t.bodySmall?.copyWith(
                    color: state == Transfer.failed ? c.error : c.textSecondary,
                  ),
                ),
                if (store.resume[material.id] != null)
                  Text('上次播放 02:04', style: t.bodySmall),
              ],
            ),
            if (state == Transfer.downloading)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: LinearProgressIndicator(),
              ),
            if (!selecting && !wide) actions,
          ],
        );
        return EditorialListRow(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (selecting)
                  Checkbox(
                    value: selected,
                    onChanged: onToggle == null ? null : (_) => onToggle!(),
                    semanticLabel: material.title,
                  ),
                Expanded(child: details),
                if (wide && !selecting) ...[const SizedBox(width: 16), actions],
              ],
            ),
          ),
        );
      },
    );
  }
}

class PlayerPreview extends StatelessWidget {
  const PlayerPreview({super.key, required this.material, required this.store});
  final LearningMaterial material;
  final PreviewStore store;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('播放器（導頁示意）')),
    body: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 700),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.headphones_outlined, size: 48),
              const SizedBox(height: 16),
              Text(
                material.title,
                style: EditorialTypography.english(context, size: 26),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              const Text(
                '正式版將開啟既有 PlayerPage；原型不播放或下載音訊。',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('返回搜尋結果'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

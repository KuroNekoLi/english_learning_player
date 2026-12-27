// WP-35 Phase 1: isolated, synthetic, interactive UI prototype.
// No Firebase, disk persistence, audio engine or production navigation writes.
import 'package:material_ui/material_ui.dart';
import 'package:english_learning_player/core/design_system/editorial_theme.dart';
import 'package:english_learning_player/core/design_system/editorial_tokens.dart';
import 'package:english_learning_player/core/design_system/editorial_typography.dart';
import 'package:english_learning_player/core/design_system/editorial_components.dart';
import 'package:english_learning_player/features/library/domain/cloud_material_criteria.dart';
import 'package:english_learning_player/features/library/domain/material_repository.dart';

void main() => runApp(const AdaptivePreviewApp());

const _owner = 'wp35-preview';
final _now = DateTime.utc(2026, 12, 9, 6);
const _cnn = 'UCupvZG-5ko_eiXAupbDfxWw';
const _wsj = 'UCK7tptUDHh-RYDsdxO1-5QQ';
const _bloomberg = 'UCIALMKvObZNtJ6AmdCLP7Lg';
const _labels = ['教材庫', '雲端教材', '單字庫', '設定'];
const _icons = [
  Icons.library_books_outlined,
  Icons.cloud_outlined,
  Icons.book_outlined,
  Icons.settings_outlined,
];
const _periods = {
  CloudMaterialPeriod.today: '本日',
  CloudMaterialPeriod.threeDays: '近三天',
  CloudMaterialPeriod.sevenDays: '近七天',
};

enum _Transfer { remote, partial, downloading, failed, ready }

LearningMaterial _lesson(
  String id,
  String source,
  String title,
  int seconds,
  int day,
  int hour,
) => LearningMaterial(
  id: id,
  ownerId: _owner,
  title: title,
  audioAssetId: id,
  status: MaterialStatus.cloudReady,
  isPlatform: true,
  createdAt: _now,
  publishedAt: DateTime.utc(2026, 12, day, hour),
  sourceChannelId: source,
  sourceChannelName: knownNewsChannels[source],
  durationMs: seconds * 1000,
  hasOfflineAudio: false,
  cloudSubtitleLanguages: const ['en', 'zh-tw'],
  hasCloudLearning: true,
);
final _lessons = [
  _lesson(
    'a',
    _cnn,
    'How artificial intelligence is changing the way we work',
    536,
    9,
    3,
  ),
  _lesson(
    'b',
    _cnn,
    'Why the future of technology needs human oversight',
    372,
    8,
    22,
  ),
  _lesson(
    'c',
    _wsj,
    'Inside the changing landscape of Arctic security',
    651,
    8,
    18,
  ),
  _lesson(
    'd',
    bbcNewsChannelId,
    'How cities are adapting to extreme weather',
    473,
    8,
    11,
  ),
  _lesson(
    'e',
    _bloomberg,
    'What the next generation of clean energy could look like',
    602,
    7,
    8,
  ),
  _lesson(
    'f',
    bbcNewsChannelId,
    'The changing role of urban transport',
    410,
    5,
    9,
  ),
  _lesson(
    'g',
    _wsj,
    'What global shipping routes tell us about trade',
    337,
    4,
    9,
  ),
  _lesson('h', bbcNewsChannelId, 'How scientists study the ocean', 490, 3, 9),
];

class AdaptivePreviewApp extends StatefulWidget {
  const AdaptivePreviewApp({super.key});
  @override
  State<AdaptivePreviewApp> createState() => _AdaptivePreviewAppState();
}

class _AdaptivePreviewAppState extends State<AdaptivePreviewApp> {
  bool dark = false;
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: EditorialTheme.light,
    darkTheme: EditorialTheme.dark,
    themeMode: dark ? ThemeMode.dark : ThemeMode.light,
    home: AdaptivePreviewShell(
      dark: dark,
      onTheme: (v) => setState(() => dark = v),
    ),
  );
}

class AdaptivePreviewShell extends StatefulWidget {
  const AdaptivePreviewShell({
    super.key,
    required this.dark,
    required this.onTheme,
  });
  final bool dark;
  final ValueChanged<bool> onTheme;
  @override
  State<AdaptivePreviewShell> createState() => _AdaptivePreviewShellState();
}

class _AdaptivePreviewShellState extends State<AdaptivePreviewShell> {
  int destination = 1;
  CloudMaterialPeriod period = CloudMaterialPeriod.today;
  Set<String> sources = knownNewsChannels.keys.toSet();
  DateTimeRange? customRange;
  final query = TextEditingController();
  final feedScroll = ScrollController();
  final transfers = <String, _Transfer>{
    'c': _Transfer.partial,
    'd': _Transfer.ready,
  };
  final positions = <String, double>{'c': 252};
  LearningMaterial? current;
  bool playing = false,
      fullPlayer = false,
      refreshing = false,
      refreshFailed = false,
      offline = false;
  bool selecting = false, searchExpanded = false, sourcesExpanded = false;
  final selected = <String>{};
  int playerTab = 0;
  bool splitWorkspace = false;
  bool focusedReading = false;
  final transcriptScroll = ScrollController();
  final studyScroll = ScrollController();
  final savedWords = <String>{'oversight', 'resilient', 'accountable'};
  @override
  void dispose() {
    query.dispose();
    feedScroll.dispose();
    transcriptScroll.dispose();
    studyScroll.dispose();
    super.dispose();
  }

  List<LearningMaterial> get results {
    final criteria = period == CloudMaterialPeriod.custom && customRange != null
        ? CloudMaterialCriteria(
            channelIds: sources,
            startDay: customRange!.start,
            endDay: customRange!.end,
          )
        : CloudMaterialCriteria.relative(sources, period, _now);
    final needle = query.text.trim().toLowerCase();
    return criteria
        .apply(_lessons, _owner)
        .where((m) => m.title.toLowerCase().contains(needle))
        .toList();
  }

  void changeDestination(int value) => setState(() => destination = value);
  void changeFilters(VoidCallback change) {
    setState(() {
      change();
      selected.clear();
    });
    if (feedScroll.hasClients) feedScroll.jumpTo(0);
  }

  void openLesson(LearningMaterial item) {
    setState(() {
      if (current?.id != item.id) {
        current = item;
        playerTab = 0;
        if (transcriptScroll.hasClients) transcriptScroll.jumpTo(0);
        if (studyScroll.hasClients) studyScroll.jumpTo(0);
      }
      playing = true;
      fullPlayer = true;
    });
  }

  void togglePlayback() => setState(() => playing = !playing);
  void seek(double position) {
    final item = current;
    if (item == null) return;
    setState(
      () => positions[item.id] = position.clamp(0.0, item.durationMs! / 1000),
    );
  }

  Future<void> refresh() async {
    if (refreshing) return;
    setState(() {
      refreshing = true;
      refreshFailed = false;
    });
    await Future<void>.delayed(const Duration(milliseconds: 450));
    if (mounted) {
      setState(() {
        refreshing = false;
        refreshFailed = offline;
      });
    }
  }

  Future<void> download(LearningMaterial item) async {
    if (transfers[item.id] == _Transfer.downloading ||
        transfers[item.id] == _Transfer.ready) {
      return;
    }
    setState(() => transfers[item.id] = _Transfer.downloading);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    if (mounted) {
      setState(
        () => transfers[item.id] = offline ? _Transfer.failed : _Transfer.ready,
      );
    }
  }

  Future<void> downloadSelection() async {
    final batch = results.where((m) => selected.contains(m.id)).toList();
    setState(() {
      selecting = false;
      selected.clear();
    });
    for (final m in batch) {
      if (!mounted) return;
      await download(m);
    }
  }

  Future<void> dateRange() async {
    final initial = DateTimeRange(
      start: DateTime(2026, 12, 3),
      end: DateTime(2026, 12, 9),
    );
    final result = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2026, 1),
      lastDate: DateTime(2026, 12, 9),
      initialDateRange: customRange ?? initial,
    );
    if (result != null && mounted) {
      changeFilters(() {
        customRange = DateTimeRange(
          start: DateTime.utc(
            result.start.year,
            result.start.month,
            result.start.day,
          ),
          end: DateTime.utc(result.end.year, result.end.month, result.end.day),
        );
        period = CloudMaterialPeriod.custom;
      });
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth,
          compact = width < 600,
          wide = width >= 900;
      final c = EditorialColors.of(context);
      return Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: Stack(
                  children: [
                    ExcludeSemantics(
                      excluding: fullPlayer,
                      child: IgnorePointer(
                        ignoring: fullPlayer,
                        child: Row(
                          children: [
                            if (!compact) ...[
                              NavigationRail(
                                key: const Key('adaptive-rail'),
                                backgroundColor: c.surface,
                                extended: wide && width >= 900,
                                minExtendedWidth: 192,
                                labelType: wide
                                    ? NavigationRailLabelType.none
                                    : NavigationRailLabelType.all,
                                selectedIndex: destination,
                                onDestinationSelected: changeDestination,
                                leading: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 16,
                                  ),
                                  child: Text(
                                    wide ? 'ELP.' : 'ELP',
                                    style: EditorialTypography.english(
                                      context,
                                      size: 24,
                                    ),
                                  ),
                                ),
                                destinations: [
                                  for (var i = 0; i < _labels.length; i++)
                                    NavigationRailDestination(
                                      icon: Icon(_icons[i]),
                                      label: Text(_labels[i]),
                                    ),
                                ],
                              ),
                              const VerticalDivider(width: 1),
                            ],
                            Expanded(
                              child: IndexedStack(
                                index: destination,
                                children: [
                                  _library(context),
                                  _feed(context, wide: wide),
                                  _words(context),
                                  _settings(context),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (fullPlayer && current != null)
                      Positioned.fill(
                        child: Material(
                          color: c.background,
                          child: _player(context),
                        ),
                      ),
                  ],
                ),
              ),
              if (!fullPlayer && current != null) _miniPlayer(context, compact),
              if (compact && !fullPlayer)
                NavigationBar(
                  key: const Key('adaptive-bottom'),
                  backgroundColor: c.surface,
                  selectedIndex: destination,
                  onDestinationSelected: changeDestination,
                  destinations: [
                    for (var i = 0; i < _labels.length; i++)
                      NavigationDestination(
                        icon: Icon(_icons[i]),
                        label: _labels[i],
                      ),
                  ],
                ),
            ],
          ),
        ),
      );
    },
  );

  Widget _feed(BuildContext context, {required bool wide}) {
    final c = EditorialColors.of(context), t = Theme.of(context).textTheme;
    final list = results;
    final resumable = _lessons.firstWhere((m) => m.id == 'c');
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1050),
        child: CustomScrollView(
          key: const PageStorageKey('feed-scroll'),
          controller: feedScroll,
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
              sliver: SliverList.list(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'DAILY BRIEFING',
                              style: t.labelSmall?.copyWith(
                                color: c.primary,
                                letterSpacing: 1.6,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '今天學點什麼？',
                              style: wide ? t.headlineMedium : t.headlineSmall,
                            ),
                            Text('12 月 9 日，星期三 · 原型資料', style: t.bodySmall),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: '重新整理索引',
                        onPressed: refreshing ? null : refresh,
                        icon: refreshing
                            ? const SizedBox.square(
                                dimension: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.refresh),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _ContinueCard(
                    item: resumable,
                    position: positions[resumable.id] ?? 0,
                    onPlay: () => openLesson(resumable),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(child: Text('最新新聞', style: t.titleLarge)),
                      if (!wide)
                        IconButton(
                          tooltip: searchExpanded ? '收合搜尋' : '搜尋教材',
                          onPressed: () =>
                              setState(() => searchExpanded = !searchExpanded),
                          icon: Icon(
                            searchExpanded ? Icons.close : Icons.search,
                          ),
                        ),
                    ],
                  ),
                  if (wide || searchExpanded || query.text.isNotEmpty)
                    TextField(
                      controller: query,
                      onChanged: (_) => changeFilters(() {}),
                      decoration: InputDecoration(
                        prefixIcon: const Icon(Icons.search),
                        hintText: '搜尋教材標題',
                        suffixIcon: query.text.isEmpty
                            ? null
                            : IconButton(
                                tooltip: '清除搜尋',
                                onPressed: () => changeFilters(query.clear),
                                icon: const Icon(Icons.close),
                              ),
                      ),
                    ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      for (final entry in _periods.entries)
                        ChoiceChip(
                          label: Text(entry.value),
                          selected: period == entry.key,
                          onSelected: (_) =>
                              changeFilters(() => period = entry.key),
                        ),
                      FilterChip(
                        label: Text(
                          period == CloudMaterialPeriod.custom
                              ? '自訂日期 ✓'
                              : '自訂日期',
                        ),
                        selected: period == CloudMaterialPeriod.custom,
                        onSelected: (_) => dateRange(),
                      ),
                    ],
                  ),
                  if (!wide)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () =>
                            setState(() => sourcesExpanded = !sourcesExpanded),
                        icon: Icon(
                          sourcesExpanded ? Icons.expand_less : Icons.tune,
                        ),
                        label: Text(
                          sources.length == knownNewsChannels.length
                              ? '來源 · 全部 4 個'
                              : '來源 · 已選 ${sources.length} 個',
                        ),
                      ),
                    ),
                  if (wide || sourcesExpanded)
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        FilterChip(
                          label: const Text('全部來源'),
                          selected: sources.length == knownNewsChannels.length,
                          onSelected: (v) => changeFilters(
                            () => sources = v
                                ? knownNewsChannels.keys.toSet()
                                : {},
                          ),
                        ),
                        for (final entry in knownNewsChannels.entries)
                          FilterChip(
                            label: Text(entry.value),
                            selected: sources.contains(entry.key),
                            onSelected: (v) => changeFilters(
                              () => v
                                  ? sources.add(entry.key)
                                  : sources.remove(entry.key),
                            ),
                          ),
                      ],
                    ),
                  const SizedBox(height: 8),
                  if (refreshFailed || offline)
                    Container(
                      padding: const EdgeInsets.all(12),
                      color: c.activeSubtitle,
                      child: Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 8,
                        children: [
                          Icon(Icons.cloud_off, color: c.textSecondary),
                          Text(
                            refreshFailed ? '索引更新失敗，保留上次資料' : '離線模式 · 已保存索引',
                            style: t.bodySmall,
                          ),
                          if (refreshFailed)
                            TextButton(
                              onPressed: refresh,
                              child: const Text('重試'),
                            ),
                        ],
                      ),
                    )
                  else
                    Text(
                      refreshing ? '背景更新中 · 可繼續瀏覽' : '索引已確認 · 15:16（模擬）',
                      style: t.bodySmall,
                    ),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '找到 ${list.length} 部教材',
                          style: t.titleMedium,
                        ),
                      ),
                      TextButton(
                        onPressed: () => setState(() {
                          selecting = !selecting;
                          selected.clear();
                        }),
                        child: Text(selecting ? '取消' : '多選'),
                      ),
                    ],
                  ),
                  if (selecting)
                    Wrap(
                      spacing: 8,
                      children: [
                        TextButton(
                          onPressed: () => setState(
                            () => selected.addAll(
                              list
                                  .where(
                                    (m) =>
                                        transfers[m.id] != _Transfer.ready &&
                                        transfers[m.id] !=
                                            _Transfer.downloading,
                                  )
                                  .map((m) => m.id),
                            ),
                          ),
                          child: const Text('全選可下載'),
                        ),
                        FilledButton(
                          onPressed: selected.isEmpty
                              ? null
                              : downloadSelection,
                          child: Text('下載所選 ${selected.length} 部'),
                        ),
                      ],
                    ),
                ],
              ),
            ),
            if (list.isEmpty)
              SliverPadding(
                padding: const EdgeInsets.all(24),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    children: [
                      Icon(Icons.search_off, size: 40, color: c.textSecondary),
                      const SizedBox(height: 12),
                      Text('沒有符合條件的教材', style: t.titleMedium),
                      const Text('試試其他來源或擴大日期範圍。'),
                      TextButton(
                        onPressed: () => changeFilters(() {
                          period = CloudMaterialPeriod.sevenDays;
                          sources = knownNewsChannels.keys.toSet();
                          query.clear();
                        }),
                        child: const Text('改查近七天'),
                      ),
                    ],
                  ),
                ),
              )
            else
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                sliver: SliverList.builder(
                  itemCount: list.length,
                  itemBuilder: (context, i) {
                    final m = list[i];
                    final transfer = transfers[m.id] ?? _Transfer.remote;
                    return _NewsRow(
                      item: m,
                      transfer: transfer,
                      selecting: selecting,
                      selected: selected.contains(m.id),
                      onSelect:
                          transfer == _Transfer.ready ||
                              transfer == _Transfer.downloading
                          ? null
                          : (v) => setState(
                              () => v == true
                                  ? selected.add(m.id)
                                  : selected.remove(m.id),
                            ),
                      onPlay: () => openLesson(m),
                      onDownload: () => download(m),
                    );
                  },
                ),
              ),
            const SliverToBoxAdapter(child: SizedBox(height: 24)),
          ],
        ),
      ),
    );
  }

  Widget _library(BuildContext context) =>
      _simplePage(context, '我的教材', '已下載與待補齊的教材', [
        for (final m in _lessons.where(
          (m) =>
              transfers[m.id] == _Transfer.ready ||
              transfers[m.id] == _Transfer.partial,
        ))
          _NewsRow(
            item: m,
            transfer: transfers[m.id]!,
            selecting: false,
            selected: false,
            onSelect: null,
            onPlay: () => openLesson(m),
            onDownload: () => download(m),
          ),
        OutlinedButton(
          onPressed: () => changeDestination(1),
          child: const Text('探索雲端教材'),
        ),
      ]);
  Widget _words(BuildContext context) =>
      _simplePage(context, '我的單字庫', '已收藏的單字（示意）', [
        for (final word in savedWords)
          ListTile(
            title: Text(word, style: EditorialTypography.english(context)),
            subtitle: Text(switch (word) {
              'oversight' => '監督；監管',
              'resilient' => '有韌性的',
              _ => '應負責任的',
            }),
            trailing: IconButton(
              tooltip: '移除 $word',
              onPressed: () => setState(() => savedWords.remove(word)),
              icon: const Icon(Icons.bookmark_remove_outlined),
            ),
          ),
        if (savedWords.isEmpty) const Text('尚無收藏單字'),
      ]);
  Widget _settings(BuildContext context) =>
      _simplePage(context, '設定', '外觀與原型情境', [
        SwitchListTile(
          title: const Text('深色模式'),
          value: widget.dark,
          onChanged: widget.onTheme,
        ),
        SwitchListTile(
          title: const Text('模擬離線'),
          subtitle: const Text('僅控制原型的同步與下載失敗情境'),
          value: offline,
          onChanged: (v) => setState(() => offline = v),
        ),
        const ListTile(
          leading: Icon(Icons.info_outline),
          title: Text('互動原型'),
          subtitle: Text('合成教材、模擬播放及下載。不連線 Firebase。'),
        ),
      ]);
  Widget _simplePage(
    BuildContext context,
    String title,
    String sub,
    List<Widget> children,
  ) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 900),
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(title, style: Theme.of(context).textTheme.headlineMedium),
          Text(sub),
          const SizedBox(height: 24),
          ...children,
        ],
      ),
    ),
  );
  Widget _miniPlayer(BuildContext context, bool compact) {
    final m = current!, c = EditorialColors.of(context);
    final pos = positions[m.id] ?? 0;
    return Material(
      color: c.surface,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          LinearProgressIndicator(
            value: pos / (m.durationMs! / 1000),
            minHeight: 3,
          ),
          Row(
            children: [
              Expanded(
                child: InkWell(
                  onTap: () => setState(() => fullPlayer = true),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          m.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: EditorialTypography.english(context, size: 16),
                        ),
                        Text(
                          '${_time(pos.round())} / ${_time(m.durationMs! ~/ 1000)} · 模擬播放',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (!compact)
                IconButton(
                  tooltip: '倒退 15 秒',
                  onPressed: () => seek(pos - 15),
                  icon: const Icon(Icons.replay_10),
                ),
              IconButton(
                tooltip: playing ? '暫停迷你播放器' : '播放迷你播放器',
                onPressed: togglePlayback,
                icon: Icon(
                  playing ? Icons.pause_circle_filled : Icons.play_circle_fill,
                  size: 32,
                ),
              ),
              IconButton(
                tooltip: '展開播放器',
                onPressed: () => setState(() => fullPlayer = true),
                icon: const Icon(Icons.expand_less),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _player(BuildContext context) {
    final item = current!;
    final c = EditorialColors.of(context);
    final pos = positions[item.id] ?? 0;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final desktop = width >= 900;
        final canSplit = width >= 1200;
        final split = canSplit && splitWorkspace;
        final gutter = desktop ? 24.0 : 16.0;
        final active = _cueAt(pos);
        return Column(
          children: [
            Row(
              children: [
                IconButton(
                  tooltip: '返回並保留播放',
                  onPressed: () => setState(() => fullPlayer = false),
                  icon: const Icon(Icons.keyboard_arrow_down),
                ),
                Expanded(
                  child: Text(
                    item.title,
                    style: EditorialTypography.english(context, size: 17),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IconButton(
                  tooltip: '離線下載目前教材',
                  onPressed: () => download(item),
                  icon: const Icon(Icons.download_outlined),
                ),
              ],
            ),
            const Divider(height: 1),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: gutter),
              child: Row(
                children: [
                  Expanded(
                    child: EditorialLanguageControl(
                      options: split
                          ? const {1: '單字片語', 2: '文法解析'}
                          : const {0: '逐句字幕', 1: '單字片語', 2: '文法解析'},
                      selected: split && playerTab == 0 ? 1 : playerTab,
                      onChanged: (v) => setState(() => playerTab = v),
                    ),
                  ),
                  if (desktop && !split)
                    IconButton(
                      tooltip: focusedReading ? '寬版閱讀' : '專注閱讀',
                      onPressed: () =>
                          setState(() => focusedReading = !focusedReading),
                      icon: Icon(
                        focusedReading
                            ? Icons.fullscreen
                            : Icons.fullscreen_exit,
                      ),
                    ),
                  if (canSplit)
                    IconButton(
                      tooltip: split ? '單欄學習' : '雙欄學習',
                      onPressed: () => setState(() {
                        splitWorkspace = !splitWorkspace;
                        if (!splitWorkspace) playerTab = 0;
                      }),
                      icon: Icon(
                        split
                            ? Icons.view_agenda_outlined
                            : Icons.view_week_outlined,
                        color: split ? c.primary : c.textSecondary,
                      ),
                    ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: Padding(
                padding: EdgeInsets.fromLTRB(gutter, 0, gutter, 0),
                child: split
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            flex: 7,
                            child: _transcript(context, active, desktop: true),
                          ),
                          const SizedBox(width: 16),
                          const VerticalDivider(width: 1),
                          const SizedBox(width: 16),
                          Expanded(
                            flex: 3,
                            child: _studyPanel(
                              context,
                              active,
                              playerTab == 2 ? 2 : 1,
                              contextual: true,
                            ),
                          ),
                        ],
                      )
                    : Center(
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: desktop && focusedReading
                                ? 900
                                : double.infinity,
                          ),
                          child: playerTab == 0
                              ? _transcript(context, active, desktop: desktop)
                              : _studyPanel(
                                  context,
                                  active,
                                  playerTab,
                                  contextual: false,
                                ),
                        ),
                      ),
              ),
            ),
            _transport(context, item, pos, desktop: desktop),
          ],
        );
      },
    );
  }

  int? _cueAt(double pos) {
    for (var i = 0; i < _cueTimes.length; i++) {
      if (pos >= _cueTimes[i] && pos < _cueTimes[i] + 12) return i;
    }
    return null;
  }

  void _playCue(int index) {
    seek(_cueTimes[index].toDouble());
    setState(() => playing = true);
  }

  Widget _transcript(
    BuildContext context,
    int? active, {
    required bool desktop,
  }) {
    final c = EditorialColors.of(context), t = Theme.of(context).textTheme;
    return ListView(
      key: const Key('workspace-transcript'),
      controller: transcriptScroll,
      padding: EdgeInsets.symmetric(vertical: desktop ? 12 : 16),
      children: [
        Row(
          children: [
            Expanded(child: Text('逐句字幕 · 模擬內容', style: t.bodySmall)),
            if (active == null) Text('目前位置無示意字幕', style: t.bodySmall),
          ],
        ),
        const SizedBox(height: 8),
        for (var i = 0; i < _cueTimes.length; i++)
          Container(
            key: ValueKey('workspace-cue-$i'),
            margin: EdgeInsets.only(bottom: desktop ? 8 : 12),
            padding: EdgeInsets.fromLTRB(
              12,
              desktop ? 4 : 8,
              8,
              desktop ? 10 : 12,
            ),
            decoration: BoxDecoration(
              color: i == active ? c.activeSubtitle : c.surface,
              border: Border(
                left: BorderSide(
                  color: i == active ? c.primary : c.divider,
                  width: 3,
                ),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(_time(_cueTimes[i]), style: t.bodySmall),
                    ),
                    if (i == active)
                      Text(
                        '目前句',
                        style: t.labelSmall?.copyWith(color: c.primary),
                      ),
                    if (desktop)
                      IconButton(
                        tooltip: '播放本句 ${_time(_cueTimes[i])}',
                        onPressed: () => _playCue(i),
                        icon: Icon(Icons.play_arrow, color: c.primary),
                        visualDensity: VisualDensity.compact,
                      ),
                  ],
                ),
                Text(
                  _cueEnglish[i],
                  style: EditorialTypography.english(context, size: 21),
                ),
                const SizedBox(height: 4),
                Text(
                  _cueChinese[i],
                  style: EditorialTypography.translation(context),
                ),
                if (!desktop)
                  TextButton.icon(
                    onPressed: () => _playCue(i),
                    icon: const Icon(Icons.play_arrow),
                    label: const Text('播放本句'),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _studyPanel(
    BuildContext context,
    int? active,
    int tab, {
    required bool contextual,
  }) {
    final t = Theme.of(context).textTheme, c = EditorialColors.of(context);
    final indices = contextual
        ? (active == null ? <int>[] : [active])
        : List<int>.generate(_cueTimes.length, (i) => i);
    return ListView(
      key: const Key('workspace-study'),
      controller: studyScroll,
      padding: const EdgeInsets.symmetric(vertical: 12),
      children: [
        Text(tab == 1 ? '單字片語 · 模擬內容' : '文法解析 · 模擬內容', style: t.titleMedium),
        if (contextual) ...[
          const SizedBox(height: 8),
          Text(
            active == null ? '目前位置無示意教材' : '目前句 · ${_time(_cueTimes[active])}',
            style: t.bodySmall?.copyWith(color: c.primary),
          ),
          if (active != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                _cueEnglish[active],
                style: EditorialTypography.english(context, size: 17),
              ),
            ),
        ],
        if (indices.isEmpty) const Text('選取一個示意字幕句子，即可查看對應解析。'),
        for (final i in indices)
          EditorialListRow(
            child: ListTile(
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 4,
                vertical: 8,
              ),
              title: Text(
                tab == 1 ? _cueWords[i] : _cueGrammar[i],
                style: EditorialTypography.english(context, size: 18),
              ),
              subtitle: Text(
                tab == 1 ? _cueDefinitions[i] : _cueGrammarNotes[i],
              ),
              trailing: tab == 1
                  ? IconButton(
                      tooltip: '收藏 ${_cueWords[i]}',
                      icon: Icon(
                        savedWords.contains(_cueWords[i])
                            ? Icons.bookmark
                            : Icons.bookmark_border,
                      ),
                      onPressed: () => setState(
                        () => savedWords.contains(_cueWords[i])
                            ? savedWords.remove(_cueWords[i])
                            : savedWords.add(_cueWords[i]),
                      ),
                    )
                  : null,
            ),
          ),
      ],
    );
  }

  Widget _transport(
    BuildContext context,
    LearningMaterial item,
    double pos, {
    required bool desktop,
  }) {
    final c = EditorialColors.of(context);
    final duration = item.durationMs! / 1000;
    final previous = IconButton(
      tooltip: '上一句',
      onPressed: () => seek(pos - 12),
      icon: const Icon(Icons.skip_previous),
    );
    final play = IconButton.filled(
      tooltip: playing ? '暫停播放' : '開始播放',
      onPressed: togglePlayback,
      style: IconButton.styleFrom(
        backgroundColor: c.primary,
        foregroundColor: c.onPrimary,
      ),
      icon: Icon(
        playing ? Icons.pause : Icons.play_arrow,
        color: c.onPrimary,
        size: desktop ? 26 : 32,
      ),
    );
    final next = IconButton(
      tooltip: '下一句',
      onPressed: () => seek(pos + 12),
      icon: const Icon(Icons.skip_next),
    );
    return Material(
      key: const Key('workspace-transport'),
      color: c.surface,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: desktop ? 24 : 12,
          vertical: desktop ? 4 : 12,
        ),
        child: desktop
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Text(_time(pos.round())),
                      Expanded(
                        child: Slider(
                          value: pos,
                          max: duration,
                          onChanged: seek,
                        ),
                      ),
                      Text(_time(duration.round())),
                    ],
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [previous, play, next],
                  ),
                ],
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Slider(value: pos, max: duration, onChanged: seek),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(_time(pos.round())),
                      Text(_time(duration.round())),
                    ],
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [previous, play, next],
                  ),
                ],
              ),
      ),
    );
  }
}

// Sparse synthetic sample cues, including the resumed position at 4:12.
const _cueTimes = [0, 12, 24, 36, 240, 252, 264, 276];
const _cueEnglish = [
  'Technology is changing the way people learn.',
  'We need to make room for human judgment.',
  'The challenge is to build trust over time.',
  'Small improvements can make a lasting difference.',
  'People must remain accountable for decisions.',
  'Effective oversight starts with clear responsibilities.',
  'Resilient systems can adapt to unexpected changes.',
  'Good tools support people rather than replace them.',
];
const _cueChinese = [
  '科技正在改變人們學習的方式。',
  '我們需要保留人類判斷的空間。',
  '挑戰在於逐步建立信任。',
  '小小的改善可以帶來長遠的影響。',
  '人們必須為決策負責。',
  '有效的監督始於明確的責任分工。',
  '具備韌性的系統能適應意外變化。',
  '好的工具支援人類，而非取代人類。',
];
const _cueWords = [
  'change the way',
  'make room for',
  'build trust',
  'lasting difference',
  'accountable',
  'oversight',
  'resilient',
  'rather than',
];
const _cueDefinitions = [
  '改變⋯的方式',
  '為⋯留出空間',
  '建立信任',
  '持久的改變',
  '應負責任的',
  '監督；監管',
  '有韌性的',
  '而不是',
];
const _cueGrammar = [
  'the way + 子句',
  'need to + V',
  'The challenge is to + V',
  'make + N',
  'must + V',
  'start with + N',
  'can + V',
  'rather than + V',
];
const _cueGrammarNotes = [
  '描述某件事發生的方式。',
  '表示必要性。',
  '不定詞用作主詞補語。',
  '描述造成的結果。',
  '表達義務。',
  '表示起點。',
  '表達能力。',
  '連接相對的動作。',
];

String _time(int s) => '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';

class _ContinueCard extends StatelessWidget {
  const _ContinueCard({
    required this.item,
    required this.position,
    required this.onPlay,
  });
  final LearningMaterial item;
  final double position;
  final VoidCallback onPlay;
  @override
  Widget build(BuildContext context) {
    final c = EditorialColors.of(context), t = Theme.of(context).textTheme;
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
                letterSpacing: 1.4,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: EditorialTypography.english(context, size: 18),
                      ),
                      Text(
                        '上次進度 ${_time(position.round())} / ${_time(item.durationMs! ~/ 1000)}',
                        style: t.bodySmall,
                      ),
                    ],
                  ),
                ),
                IconButton.filled(
                  tooltip: '繼續學習',
                  style: IconButton.styleFrom(
                    backgroundColor: c.primary,
                    foregroundColor: c.onPrimary,
                  ),
                  onPressed: onPlay,
                  icon: Icon(Icons.play_arrow, color: c.onPrimary),
                ),
              ],
            ),
            const SizedBox(height: 12),
            LinearProgressIndicator(
              value: position / (item.durationMs! / 1000),
            ),
          ],
        ),
      ),
    );
  }
}

class _NewsRow extends StatelessWidget {
  const _NewsRow({
    required this.item,
    required this.transfer,
    required this.selecting,
    required this.selected,
    required this.onSelect,
    required this.onPlay,
    required this.onDownload,
  });
  final LearningMaterial item;
  final _Transfer transfer;
  final bool selecting, selected;
  final ValueChanged<bool?>? onSelect;
  final VoidCallback onPlay, onDownload;
  @override
  Widget build(BuildContext context) {
    final c = EditorialColors.of(context), t = Theme.of(context).textTheme;
    final state = switch (transfer) {
      _Transfer.remote => '雲端可用',
      _Transfer.partial => '離線待補齊',
      _Transfer.downloading => '下載中',
      _Transfer.failed => '下載失敗 · 重試',
      _Transfer.ready => '離線完整',
    };
    final date = item.publishedAt!.add(const Duration(hours: 8));
    return EditorialListRow(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            if (selecting)
              Checkbox(
                value: selected,
                onChanged: onSelect,
                semanticLabel: '選取 ${item.title}',
              ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${item.sourceChannelName} · ${date.month}/${date.day} ${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')} · ${_time(item.durationMs! ~/ 1000)}',
                    style: t.labelSmall?.copyWith(color: c.primary),
                  ),
                  const SizedBox(height: 4),
                  InkWell(
                    onTap: selecting ? () => onSelect?.call(!selected) : onPlay,
                    child: Text(
                      item.title,
                      style: EditorialTypography.english(context, size: 19),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text('雙語字幕 · 學習教材', style: t.bodySmall),
                  Text(
                    state,
                    style: t.bodySmall?.copyWith(
                      color: transfer == _Transfer.failed
                          ? c.error
                          : c.textSecondary,
                    ),
                  ),
                  if (transfer == _Transfer.downloading)
                    const LinearProgressIndicator(value: .55),
                ],
              ),
            ),
            if (!selecting) ...[
              IconButton(
                tooltip: transfer == _Transfer.ready
                    ? '離線完整'
                    : transfer == _Transfer.partial
                    ? '補齊教材'
                    : transfer == _Transfer.failed
                    ? '重試下載'
                    : '離線下載',
                onPressed:
                    transfer == _Transfer.ready ||
                        transfer == _Transfer.downloading
                    ? null
                    : onDownload,
                icon: Icon(
                  transfer == _Transfer.ready
                      ? Icons.check_circle_outline
                      : Icons.download_outlined,
                ),
              ),
              IconButton.filledTonal(
                tooltip: '開始學習 ${item.title}',
                style: IconButton.styleFrom(
                  backgroundColor: c.activeSubtitle,
                  foregroundColor: c.primary,
                ),
                onPressed: onPlay,
                icon: Icon(Icons.play_arrow, color: c.primary),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

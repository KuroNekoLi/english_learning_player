import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/edition.dart';
import '../../providers/edition_view_model.dart';
import '../widgets/edition_widgets.dart';
import 'practice_page.dart';
import '../../providers/practice_view_model.dart';
import '../catalog/shelf_view.dart';

class JournalPage extends ConsumerStatefulWidget {
  const JournalPage({super.key});
  @override
  ConsumerState<JournalPage> createState() => _JournalPageState();
}

class _JournalPageState extends ConsumerState<JournalPage> {
  bool shelf = false;
  String category = '全部';
  final scroll = ScrollController();
  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  void _tab(bool next) {
    if (scroll.hasClients) scroll.jumpTo(0);
    setState(() {
      shelf = next;
      category = '全部';
    });
  }

  Future<void> _enter() async {
    final practice = ref.read(practiceProvider.notifier);
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => PracticePage(fromShelf: shelf)),
    );
    if (!mounted) return;
    practice.close();
    if (!shelf && ref.read(practiceProvider).review) _tab(true);
  }

  void _open(Story story, {int? index}) {
    ref.read(practiceProvider.notifier).open(story, index: index);
    _enter();
  }

  void _review(List<Clip> clips) {
    ref.read(practiceProvider.notifier).review(clips);
    _enter();
  }

  @override
  Widget build(BuildContext context) {
    final journal = ref.watch(editionProvider);
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, box) {
            final margin = box.maxWidth < 600 ? 18.0 : box.maxWidth * .05;
            final compact = box.maxWidth < 600 || context.largeType;
            final width = (box.maxWidth - 2 * margin).clamp(0.0, 1152.0);
            return SingleChildScrollView(
              controller: scroll,
              child: Center(
                child: Column(
                  children: [
                    SizedBox(
                      width: width,
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          vertical: compact ? 6 : 12,
                        ),
                        child: _header(journal, compact, width),
                      ),
                    ),
                    const Divider(height: 1),
                    SizedBox(
                      width: width,
                      child: Padding(
                        padding: EdgeInsets.only(
                          top: compact ? 22 : 36,
                          bottom: 72,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (journal.temporary)
                              const Padding(
                                padding: EdgeInsets.only(bottom: 16),
                                child: Text('瀏覽器無法儲存，這次的進度只會留在目前頁面。'),
                              ),
                            if (shelf)
                              ShelfView(
                                journal: journal,
                                open: _open,
                                review: _review,
                                home: () => _tab(false),
                              )
                            else ...[
                              _Feature(
                                journal: journal,
                                open: () => _open(stories.first),
                              ),
                              SizedBox(height: compact ? 28 : 38),
                              const Divider(height: 1),
                              const SizedBox(height: 12),
                              _filters(compact),
                              const SizedBox(height: 18),
                              _selection(journal),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _header(Journal journal, bool compact, double width) {
    final brand = InkWell(
      onTap: () => _tab(false),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final height in [9.0, 22.0, 32.0, 18.0, 8.0])
            Container(
              height: height * (compact ? 0.8 : 1),
              width: compact ? 3 : 4,
              margin: const EdgeInsets.only(right: 3),
              decoration: BoxDecoration(
                color: context.ink.primary,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
          const SizedBox(width: 6),
          Text(
            'ELP',
            style: context
                .serif(compact ? 28 : 36)
                .copyWith(
                  fontWeight: FontWeight.w700,
                  color: context.ink.primary,
                ),
          ),
        ],
      ),
    );
    final theme = IconButton(
      tooltip: journal.dark ? '切換淺色' : '切換深色',
      onPressed: ref.read(editionProvider.notifier).theme,
      icon: Icon(
        journal.dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
      ),
    );
    final links = Wrap(
      spacing: compact ? 4 : 24,
      children: [
        ModeButton('今日選讀', !shelf, () => _tab(false)),
        ModeButton('我的收藏', shelf, () => _tab(true)),
      ],
    );
    if (width < 320 || context.largeType) {
      return Column(
        children: [
          Row(children: [brand, const Spacer(), theme]),
          links,
        ],
      );
    }
    return Row(
      children: [
        brand,
        SizedBox(width: compact ? 10 : 54),
        Expanded(child: links),
        if (!compact && width > 750 && journal.done.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(right: 16),
            child: Text(
              '本期已讀　${journal.done.length} / ${stories.length}',
              style: context.meta,
            ),
          ),
        theme,
      ],
    );
  }

  Widget _filters(bool compact) => Wrap(
    alignment: WrapAlignment.spaceBetween,
    crossAxisAlignment: WrapCrossAlignment.center,
    spacing: 12,
    children: [
      Text(
        '換個主題聽',
        style: TextStyle(
          fontSize: compact ? 20 : 23,
          fontWeight: FontWeight.w600,
        ),
      ),
      Wrap(
        spacing: compact ? 0 : 10,
        children: [
          for (final item in const ['全部', '生活', '旅行', '自然'])
            ModeButton(
              item,
              item == category,
              () => setState(() => category = item),
            ),
        ],
      ),
    ],
  );

  Widget _selection(Journal journal) => StoryGrid(
    items: stories
        .skip(1)
        .where((s) => category == '全部' || s.category == category)
        .toList(),
    open: _open,
    journal: journal,
  );
}

class _Feature extends StatelessWidget {
  const _Feature({required this.journal, required this.open});
  final Journal journal;
  final VoidCallback open;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final s = stories.first;
      final stack = box.maxWidth < 688 || context.largeType;
      final size = stack
          ? (box.maxWidth * .117).clamp(37.0, 54.0)
          : (box.maxWidth * .060).clamp(42.0, 72.0);
      final picture = InkWell(
        onTap: open,
        excludeFromSemantics: true,
        child: Photograph(s, ratio: stack ? 1.86 : 1.45),
      );
      final copy = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Overline('本日精選   /   鄉間散記'),
          SizedBox(height: stack ? 12 : 18),
          Text(s.title, style: context.serif(size, height: 1.03)),
          const SizedBox(height: 10),
          Text(
            s.subtitle,
            style: TextStyle(
              fontSize: stack ? 17 : 19,
              color: context.ink.textSecondary,
              letterSpacing: .8,
            ),
          ),
          const SizedBox(height: 14),
          Text('${s.level}　·　${s.lines.length} 句　·　旅行英語', style: context.meta),
          SizedBox(height: stack ? 18 : 26),
          Wrap(
            spacing: 16,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ActionButton(
                journal.progress.containsKey(s.key)
                    ? '接著聽第 ${journal.start(s) + 1} 句'
                    : journal.done.contains(s.key)
                    ? '再聽一次'
                    : '開始精聽',
                Icons.play_arrow_rounded,
                open,
              ),
              SaveButton(s.key),
            ],
          ),
        ],
      );
      if (stack) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [picture, const SizedBox(height: 22), copy],
        );
      }
      return Row(
        children: [
          Expanded(flex: 52, child: picture),
          SizedBox(width: box.maxWidth * .05),
          Expanded(flex: 48, child: copy),
        ],
      );
    },
  );
}

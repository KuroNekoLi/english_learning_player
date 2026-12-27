import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/analytics/analytics_service.dart';
import '../../../dictionary/dictionary_dependencies.dart';
import '../../providers/edition_view_model.dart';
import '../widgets/edition_widgets.dart';
import '../../providers/practice_view_model.dart';
import '../reader/article_player_route.dart';
import '../reader/listening_guide.dart';
import '../../domain/listening_picks.dart';
import '../../domain/news_catalog.dart';
import '../../providers/news_view_model.dart';
import '../widgets/news_widgets.dart';
import '../reader/missing_source_button.dart';
import '../reader/term_bookmark.dart';
import '../../domain/vocabulary.dart';
import '../practice/vocabulary_page.dart';

class LaneBar extends StatelessWidget {
  const LaneBar(this.selected, this.onChange, {super.key});
  final ListeningLane selected;
  final ValueChanged<ListeningLane> onChange;
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: LayoutBuilder(
        builder: (context, box) {
          final split = box.maxWidth < 310 || context.largeType;
          final width = split
              ? box.maxWidth / 2
              : box.maxWidth < 530
              ? box.maxWidth / 4
              : 115.0;
          return DecoratedBox(
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(color: Theme.of(context).dividerColor),
                bottom: BorderSide(color: Theme.of(context).dividerColor),
              ),
            ),
            child: Wrap(
              children: [
                for (final choice in ListeningLane.values)
                  SizedBox(
                    width: width,
                    child: Semantics(
                      selected: choice == selected,
                      child: TextButton(
                        style: TextButton.styleFrom(
                          foregroundColor: choice == selected
                              ? context.ink.primary
                              : context.ink.textSecondary,
                          padding: const EdgeInsets.symmetric(
                            vertical: 13,
                            horizontal: 2,
                          ),
                          shape: const RoundedRectangleBorder(),
                        ),
                        onPressed: () => onChange(choice),
                        child: Text(
                          choice.title,
                          style: TextStyle(
                            fontWeight: choice == selected
                                ? FontWeight.w700
                                : FontWeight.w400,
                            fontSize: 15,
                          ),
                        ),
                      ),
                    ).withUnderline(context, choice == selected),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

extension on Widget {
  Widget withUnderline(BuildContext context, bool selected) => DecoratedBox(
    decoration: BoxDecoration(
      border: Border(
        bottom: BorderSide(
          color: selected ? context.ink.primary : Colors.transparent,
          width: 2,
        ),
      ),
    ),
    child: this,
  );
}

String revisitSkipKey(VerifiedReencounter item) =>
    '${item.link.senseId}:${item.hit.article.issue?.materialId ?? item.hit.article.id}:${item.hit.index}';

class PickView extends ConsumerWidget {
  const PickView(
    this.lane,
    this.articles, {
    super.key,
    required this.archive,
    required this.onReset,
  });
  final ListeningLane lane;
  final List<Article> articles;
  final List<Article>? archive;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final journal = ref.watch(editionProvider);
    final scope = articles.where((a) => a.issue != null && a.playable).toList();
    final news = (archive ?? scope).where((a) => !a.podcast).toList();
    if (lane == ListeningLane.revisit) {
      final words = ref.watch(savedDictionaryWordsProvider).asData?.value;
      final seeds = reviewSeeds(scope, journal, {
        if (words != null)
          for (final w in words)
            w.key: {for (final c in w.originalContexts) c.materialId},
      });
      final now = DateTime.now();
      final verified = matchVerifiedRevisit(seeds, scope, now: now)
          .where((item) => !journal.isRevisitSkipped(revisitSkipKey(item), now))
          .toList();
      final verifiedExamples = verified.isEmpty
          ? matchVerifiedRevisit(seeds, scope, now: now, includeExamples: true)
                .where(
                  (item) =>
                      !journal.isRevisitSkipped(revisitSkipKey(item), now),
                )
                .toList()
          : const <VerifiedReencounter>[];
      final pairs = matchReview(seeds, news);
      return _RevisitList(
        verified,
        verifiedExamples,
        pairs,
        scope,
        news,
        seeds,
        onReset,
      );
    }
    final knownTerms = <String>{
      for (final a in scope)
        for (final note in a.notes)
          if (journal.learned.contains(WordUse(a, note).key))
            ...note.term.toLowerCase().split(RegExp(r'\s+')),
    };
    final result = personalRankNews(news, journal, knownTerms: knownTerms);
    final picks = lane == ListeningLane.easy ? result.easy : result.stretch;
    final easy = lane == ListeningLane.easy;
    final valid = journal.firstListens
        .where((r) => r.isValidComfortSample)
        .take(30);
    final sources = valid.map((e) => e.materialId).toSet().length;
    final enabled = journal.personalRecommendations;
    final summary = result.personalized
        ? '參考語速 ${result.baseline!.comfortWpm} 字／分'
        : enabled
        ? '首聽答對 ${valid.length.clamp(0, 5)}/5 次　·　${sources.clamp(0, 3)}/3 篇'
        : '依語速、句長和常見用字排序';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                easy ? '今天，放輕鬆聽' : '試試快一點的報導',
                style: context.serif(23, height: 1.2),
              ),
            ),
            IconButton(
              tooltip: '怎麼挑選？',
              onPressed: () => _explain(context, ref, journal),
              icon: const Icon(Icons.info_outline_rounded),
            ),
          ],
        ),
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    result.personalized
                        ? '個人化推薦'
                        : enabled
                        ? '正在了解你的聽力'
                        : '開啟個人化推薦',
                    style: TextStyle(
                      color: context.ink.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(summary, style: context.meta),
                ],
              ),
            ),
            Switch(
              value: enabled,
              onChanged: ref
                  .read(editionProvider.notifier)
                  .setPersonalRecommendations,
            ),
          ],
        ),
        if (enabled && !result.personalized)
          TextButton(
            onPressed: () => _explain(context, ref, journal),
            child: const Text('怎麼累積首聽紀錄？'),
          ),
        const Divider(height: 24),
        if (picks.isEmpty)
          _EmptyLane(
            result.personalized && !easy
                ? '這批沒有稍快又合適的報導。可以先從精選挑一篇，試著關掉字幕。'
                : '可比較的新聞還不夠，先聽今天的精選。',
            onReset,
          ),
        for (final pick in picks.take(8)) _NewsChoice(pick),
      ],
    );
  }

  void _explain(BuildContext context, WidgetRef ref, Journal journal) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('怎麼挑選？'),
        content: const SingleChildScrollView(
          child: Text(
            '依英文字幕估算平均語速，包含停頓。也會參考句長、用字與句型。\n\n做「聽一句」或「聽辨」時，第一次用原速聽完、不看提示也不重播就答對，算一次。累積 5 次、涵蓋至少 3 篇新聞後，就會依你的紀錄推薦。\n\n紀錄只留在這部裝置的個人帳號。',
          ),
        ),
        actions: [
          if (journal.firstListens.isNotEmpty ||
              journal.skippedRevisits.isNotEmpty)
            TextButton(
              onPressed: () async {
                final confirmed = await showDialog<bool>(
                  context: ctx,
                  builder: (dialog) => AlertDialog(
                    title: const Text('清除聽力紀錄？'),
                    content: const Text('將清除首聽、隔日練習成績和今天跳過的項目，並關閉個人化推薦。收藏會保留。'),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(dialog, false),
                        child: const Text('取消'),
                      ),
                      TextButton(
                        onPressed: () => Navigator.pop(dialog, true),
                        child: const Text('確認清除'),
                      ),
                    ],
                  ),
                );
                if (confirmed == true && context.mounted && ctx.mounted) {
                  ref.read(editionProvider.notifier).clearPersonalHistory();
                  Navigator.pop(ctx);
                }
              },
              child: const Text('清除聽力紀錄'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }
}

class _PickHeader extends StatelessWidget {
  const _PickHeader(this.title, this.caption);
  final String title, caption;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        title,
        style: context
            .serif(24, height: 1.2)
            .copyWith(fontWeight: FontWeight.w600),
      ),
      const SizedBox(height: 6),
      Text(caption, style: context.meta.copyWith(fontSize: 15)),
      const SizedBox(height: 14),
    ],
  );
}

class NewsSample extends ConsumerWidget {
  const NewsSample(this.profile, {super.key});
  final ListeningProfile profile;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final window = profile.window;
    final hit = profile.sample;
    final state = ref.watch(practiceProvider);
    final selected =
        state.queue.isNotEmpty && state.current.key == hit.clip.key;
    final playing =
        selected && ref.watch(playbackProvider).asData?.value.playing == true;
    final label = selected && state.error
        ? '重試'
        : playing
        ? '暫停'
        : '試聽 ${(profile.previewMs / 1000).round()} 秒';
    return TextButton.icon(
      onPressed: () {
        final vm = ref.read(practiceProvider.notifier);
        if (selected && !state.error) {
          vm.toggle();
        } else if (window != null) {
          vm.preview(
            hit.clip,
            window.startMs,
            window.endMs,
            () => previewUri(ref, hit.article),
          );
        } else {
          ref.play(hit);
        }
      },
      icon: Icon(
        playing
            ? Icons.pause_circle_filled_rounded
            : Icons.play_circle_fill_rounded,
        size: 28,
      ),
      label: Text(label),
    );
  }
}

class _NewsChoice extends ConsumerWidget {
  const _NewsChoice(this.pick);
  final RankedNews pick;

  Widget _title(BuildContext context, bool wide, VoidCallback play) {
    final a = pick.profile.article;
    final date = a.issue!.issuedAt?.add(const Duration(hours: 8));
    return InkWell(
      onTap: play,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${date == null ? "" : "${date.month}/${date.day}　"}${a.publisher}　/　${a.duration}',
            style: context.meta.copyWith(
              color: context.ink.primary,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 7),
          if (a.issue!.topics.isNotEmpty) ...[
            Text(
              a.issue!.topics.first,
              style: context.meta.copyWith(fontSize: 15),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 4),
          ],
          Text(
            a.story.title,
            style: context
                .serif(wide ? 25 : 20, height: 1.18)
                .copyWith(fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }

  Widget _actions(BuildContext context, WidgetRef ref, VoidCallback play) {
    final a = pick.profile.article;
    return Wrap(
      spacing: 10,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        NewsSample(pick.profile),
        TextButton(onPressed: play, child: const Text('完整聽讀')),
        if (a.moments.isNotEmpty)
          GuideButton(
            a,
            onOpen: (h) =>
                openArticlePlayer(context, ref, h.article, index: h.index),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profile = pick.profile;
    final a = profile.article;
    void play() => openArticlePlayer(
      context,
      ref,
      a,
      index: ref.read(editionProvider).start(a.story),
    );
    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= 730 && !context.largeType;
        final cover = InkWell(
          onTap: play,
          excludeFromSemantics: true,
          child: Cover(a, ratio: 16 / 9),
        );
        final title = _title(context, wide, play);
        final text = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!wide)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: title),
                  const SizedBox(width: 14),
                  SizedBox(width: box.maxWidth * .3, child: cover),
                ],
              )
            else
              title,
            const SizedBox(height: 12),
            Text(
              pick.reasons.isNotEmpty
                  ? pick.reasons.take(2).join('　／　')
                  : '每分鐘約 ${profile.wpm} 字　／　平均每句 ${profile.sentenceWords.round()} 字',
              style: context.meta.copyWith(
                color: context.ink.primary,
                fontSize: 14,
              ),
            ),
            const SizedBox(height: 12),
            _actions(context, ref, play),
          ],
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (wide)
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  SizedBox(width: box.maxWidth * .24, child: cover),
                  const SizedBox(width: 26),
                  Expanded(child: text),
                ],
              )
            else ...[
              text,
            ],
            const Divider(height: 40),
          ],
        );
      },
    );
  }
}

class _EmptyLane extends StatelessWidget {
  const _EmptyLane(this.message, this.reset);
  final String message;
  final VoidCallback reset;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(message, style: context.meta.copyWith(fontSize: 16)),
      TextButton(onPressed: reset, child: const Text('回到精選')),
    ],
  );
}

class _RevisitList extends ConsumerWidget {
  const _RevisitList(
    this.verified,
    this.verifiedExamples,
    this.pairs,
    this.articles,
    this.targets,
    this.seeds,
    this.reset,
  );
  final List<VerifiedReencounter> verified;
  final List<VerifiedReencounter> verifiedExamples;
  final List<Reencounter> pairs;
  final List<Article> articles;
  final List<Article> targets;
  final List<ReviewSeed> seeds;
  final VoidCallback reset;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final example =
        verified.isEmpty && verifiedExamples.isEmpty && pairs.isEmpty
        ? firstPair(articles, targets)
        : null;
    final original = seeds.map((s) => s.original).whereType<Hit>().firstOrNull;
    final stats = RevisitStats.compute(
      ref
          .watch(editionProvider)
          .firstListens
          .where((r) => r.attemptKey.isNotEmpty)
          .toList(),
    );
    final statsLine = stats.hasData
        ? [
            if (stats.newTotal > 0)
              '新語境首聽答對 ${stats.newUnassisted}/${stats.newTotal} 次',
            if (stats.sameTotal > 0)
              '原句首聽答對 ${stats.sameUnassisted}/${stats.sameTotal} 次',
          ].join('　／　')
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MissingSourceButton(articles, articles),
        if (statsLine != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(statsLine, style: context.meta),
          ),
        if (verified.isNotEmpty) ...[
          _PickHeader('新聞用法，在生活對話裡再聽一次', '先聽一遍，再選出對話裡出現的片語。'),
          for (final item in verified.take(6))
            _VerifiedEcho(
              item,
              key: ValueKey(
                'verified-${item.link.senseId}-${item.hit.clip.key}',
              ),
            ),
        ],
        if (pairs.isNotEmpty) ...[
          _PickHeader('這些說法，又聽到了', '在 ${pairs.length} 篇報導中，找到你練過的詞語。試試先聽再看原句。'),
          for (final pair in pairs.take(8))
            _Echo(pair, key: ValueKey(pair.hit.clip.key + pair.term)),
        ],
        if (verified.isEmpty && pairs.isEmpty) ...[
          _PickHeader(
            seeds.isEmpty ? '用一段對話暖身' : '這批新聞還沒遇到相同說法',
            seeds.isEmpty
                ? '先聽再選，範例不計分。收藏新聞原句，下次回來聽它的新用法。'
                : original == null
                ? '有新報導或情境 Podcast 時會再比對。'
                : '有新報導或情境 Podcast 時會再比對。也可以先重聽收藏的那一句。',
          ),
          if (original != null)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: ListenButton(original, name: '重聽收藏原音'),
              title: Text(
                original.article.story.title,
                style: context.serif(20),
              ),
              subtitle: Text('收藏原句　/　${original.timestamp}'),
              onTap: () => openArticlePlayer(
                context,
                ref,
                original.article,
                index: original.index,
              ),
            ),
          if (verifiedExamples.isNotEmpty) ...[
            const SizedBox(height: 12),
            const Overline('試聽範例　·　新聞 → 情境 Podcast'),
            for (final item in verifiedExamples.take(2))
              _VerifiedEcho(
                item,
                example: true,
                key: ValueKey('vex-${item.link.senseId}-${item.hit.clip.key}'),
              ),
          ] else if (example != null) ...[
            const SizedBox(height: 12),
            const Overline('試聽範例'),
            _Echo(
              example,
              example: true,
              key: ValueKey('example-${example.term}'),
            ),
          ] else if (articles.any((a) => a.notes.isNotEmpty))
            VocabularyLink(articles.firstWhere((a) => a.notes.isNotEmpty))
          else
            _EmptyLane('目前沒有可對照的原音。', reset),
        ],
      ],
    );
  }
}

/// Blind-first verified News -> Situational Podcast revisit card.
class _VerifiedEcho extends ConsumerStatefulWidget {
  const _VerifiedEcho(this.item, {super.key, this.example = false});
  final VerifiedReencounter item;
  final bool example;
  @override
  ConsumerState<_VerifiedEcho> createState() => _VerifiedEchoState();
}

class _VerifiedEchoState extends ConsumerState<_VerifiedEcho> {
  int stage = 0;
  String? choice;
  bool repeated = false;
  bool heard = false;
  bool started = false;
  VerifiedReencounter get pair => widget.item;
  Hit get hit => pair.hit;
  String get attempt =>
      '${hit.article.issue!.materialId}/${hit.article.issue!.subtitleSha256}/${hit.index}';

  List<String> get options {
    final line = hit.clip.line.english.toLowerCase();
    final other = <String>{
      for (final link in hit.article.issue!.reviewLinks)
        if (link.verified &&
            link.targetCue != hit.index &&
            !line.contains(link.exactSpan.toLowerCase()))
          link.exactSpan,
    }.take(2).toList();
    other.insert(hit.index % (other.length + 1), pair.link.exactSpan);
    return other;
  }

  void play({bool slow = false}) {
    repeated = repeated || started;
    started = true;
    if (slow) setState(() => stage = 1);
    ref.read(practiceProvider.notifier).review([
      hit.clip,
    ], onceAt: slow ? .8 : 1);
  }

  void answer(String value) {
    if (!heard || choice != null) return;
    final correct = value == pair.link.exactSpan;
    if (!widget.example) {
      final info = hit.article.issue!;
      ref
          .read(analyticsServiceProvider)
          .record(AnalyticsEvent.d1RevisitAnswered);
      ref
          .read(editionProvider.notifier)
          .recordFirstListen(
            FirstListenRecord(
              materialId: info.materialId,
              attemptKey: attempt,
              wpm: info.analysis?.pace?.wpm ?? 0,
              correct: correct,
              assisted: stage > 0,
              slowed: stage > 0,
              replayed: repeated,
              contextType: 'revisit_new',
              atMs: DateTime.now().millisecondsSinceEpoch,
            ),
          );
    }
    setState(() {
      choice = value;
      stage = 3;
    });
  }

  @override
  Widget build(BuildContext context) {
    final item = pair, link = item.link;
    final original = item.original;
    final playback = ref.watch(practiceProvider);
    ref.listen(practiceProvider, (prev, next) {
      if (started && next.completed(hit.clip.key) && !heard) {
        repeated =
            ref.read(editionProvider.notifier).previouslyHeard(hit.clip.key) ||
            repeated;
        setState(() => heard = true);
      }
    });
    final active =
        playback.queue.isNotEmpty && playback.current.key == hit.clip.key;
    final playing =
        active && ref.watch(playbackProvider).asData?.value.playing == true;
    final done = ref
        .watch(editionProvider)
        .firstListens
        .any((r) => r.attemptKey == attempt && r.contextType == 'revisit_new');
    final note = original?.article.notes
        .where(
          (n) =>
              n.index == original.index &&
              n.term.toLowerCase() == link.term.toLowerCase(),
        )
        .firstOrNull;
    final choices = options;
    final revealed = stage >= 2;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 12),
        Overline(link.isSynthetic ? '情境對話　／　合成語音' : '新聞對照'),
        const SizedBox(height: 6),
        Text(
          revealed ? link.term : hit.article.story.title,
          style: context.serif(revealed ? 28 : 23, height: 1.2),
        ),
        if (!revealed && link.scenarioZh.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 7),
            child: Text(
              link.scenarioZh,
              style: context.meta.copyWith(fontSize: 15),
            ),
          ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ActionButton(
              playing
                  ? '暫停'
                  : active && playback.error
                  ? '重新載入'
                  : heard
                  ? '再聽一次'
                  : '聽 ${((hit.article.ends[hit.index] - hit.article.starts[hit.index]) / 1000).round()} 秒',
              playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
              () {
                if (playing ||
                    (active && started && !heard && !playback.error)) {
                  ref.read(practiceProvider.notifier).toggle();
                } else {
                  play();
                }
              },
            ),
            if (heard && stage < 3)
              TextButton(
                onPressed: () =>
                    stage == 0 ? play(slow: true) : setState(() => stage++),
                child: Text(switch (stage) {
                  0 => '慢放 0.8×',
                  1 => '看英文',
                  _ => '看翻譯與用法',
                }),
              ),
            if (!revealed)
              TextButton(
                onPressed: () {
                  ref.stopNews();
                  ref
                      .read(editionProvider.notifier)
                      .skipRevisitToday(revisitSkipKey(item));
                },
                child: const Text('今天跳過'),
              ),
          ],
        ),
        if (heard && !revealed) ...[
          const SizedBox(height: 12),
          if (choices.length > 1) ...[
            Text(
              done ? '已練過這題，重練不計分' : '剛才聽到哪個說法？',
              style: context.meta.copyWith(fontSize: 16),
            ),
            const SizedBox(height: 6),
            for (final text in choices)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: OutlinedButton(
                  onPressed: () => answer(text),
                  child: Text(text),
                ),
              ),
          ] else
            TextButton(
              onPressed: () => setState(() => stage = 3),
              child: const Text('揭曉原句'),
            ),
        ],
        if (revealed) ...[
          if (choice != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                choice == link.exactSpan
                    ? '答對了！再聽聽它在新聞裡的用法。'
                    : '你選了「$choice」。再聽一次標示的片語。',
                style: context.meta.copyWith(fontSize: 16),
              ),
            ),
          Container(
            padding: const EdgeInsets.all(14),
            color: context.ink.activeSubtitle,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                QuoteText(
                  hit.clip.line.english,
                  phrase: link.exactSpan,
                  phraseOffset: item.offset,
                  size: 20,
                ),
                if (stage >= 3) ...[
                  const SizedBox(height: 8),
                  Text(hit.clip.line.chinese),
                  const SizedBox(height: 6),
                  Text(
                    link.whySameUseZh,
                    style: context.meta.copyWith(fontSize: 15),
                  ),
                ],
              ],
            ),
          ),
          if (original != null) ...[
            _Recording(original, '新聞原句'),
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (note != null)
                  TermBookmark(WordUse(original.article, note))
                else
                  SaveButton(original.clip.key),
                const Text('收藏新聞原句'),
                TextButton(
                  onPressed: () => openArticlePlayer(
                    context,
                    ref,
                    original.article,
                    index: original.index,
                  ),
                  child: Text('跳回新聞 ${original.timestamp}'),
                ),
              ],
            ),
          ],
        ],
        Wrap(
          spacing: 10,
          children: [
            TextButton(
              onPressed: () => openArticlePlayer(
                context,
                ref,
                hit.article,
                index: hit.index,
              ),
              child: Text('從 ${hit.timestamp} 聽下去'),
            ),
            if (hit.index != 0)
              TextButton(
                onPressed: () =>
                    openArticlePlayer(context, ref, hit.article, index: 0),
                child: const Text('從頭聽整集'),
              ),
          ],
        ),
        const Divider(height: 28),
      ],
    );
  }
}

class _Echo extends ConsumerStatefulWidget {
  const _Echo(this.pair, {super.key, this.example = false});
  final Reencounter pair;
  final bool example;
  @override
  ConsumerState<_Echo> createState() => _EchoState();
}

class _EchoState extends ConsumerState<_Echo> {
  bool show = false;
  @override
  Widget build(BuildContext context) {
    final pair = widget.pair;
    final hit = pair.hit, original = pair.original;
    final note = original?.article.notes
        .where((n) => n.index == original.index && n.term == pair.term)
        .firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: Text(
                pair.term,
                style: context
                    .serif(32, height: 1.1)
                    .copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            if (widget.example && original != null && note != null)
              TermBookmark(WordUse(original.article, note)),
          ],
        ),
        if (widget.example) Text('按書籤加入複習', style: context.meta),
        const SizedBox(height: 12),
        if (original != null && original.article.playable)
          _Recording(original, widget.example ? '第一段' : '收藏原句'),
        _Recording(hit, original == null ? '新聞原音' : '換篇聽'),
        if (show)
          Container(
            padding: const EdgeInsets.all(16),
            color: context.ink.activeSubtitle,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                QuoteText(
                  hit.clip.line.english,
                  phrase: pair.term,
                  phraseOffset: pair.offset,
                  size: 21,
                ),
                const SizedBox(height: 8),
                Text(
                  hit.clip.line.chinese,
                  style: context.meta.copyWith(fontSize: 16),
                ),
              ],
            ),
          ),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          children: [
            TextButton(
              onPressed: () => setState(() => show = !show),
              child: Text(show ? '隱藏原句' : '看新聞原句'),
            ),
            TextButton.icon(
              onPressed: () => openArticlePlayer(
                context,
                ref,
                hit.article,
                index: hit.index,
              ),
              icon: const Icon(Icons.play_arrow_rounded),
              label: Text('從 ${hit.timestamp} 聽下去'),
            ),
          ],
        ),
        const Divider(height: 26),
      ],
    );
  }
}

class _Recording extends ConsumerWidget {
  const _Recording(this.hit, this.label);
  final Hit hit;
  final String label;
  @override
  Widget build(BuildContext context, WidgetRef ref) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 10),
    child: Row(
      children: [
        ListenButton(hit, name: '聽$label ${hit.timestamp}'),
        const SizedBox(width: 14),
        Expanded(
          child: InkWell(
            onTap: () =>
                openArticlePlayer(context, ref, hit.article, index: hit.index),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$label　/　${hit.article.publisher}　${hit.timestamp}',
                  style: context.meta.copyWith(color: context.ink.primary),
                ),
                Text(
                  hit.article.story.title,
                  style: context.serif(19, height: 1.25),
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

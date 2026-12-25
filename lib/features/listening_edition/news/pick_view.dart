import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../dictionary/dictionary_dependencies.dart';
import '../edition_view_model.dart';
import '../edition_widgets.dart';
import '../practice_view_model.dart';
import 'article_player_route.dart';
import 'listening_guide.dart';
import 'listening_picks.dart';
import 'news_catalog.dart';
import 'news_view_model.dart';
import 'news_widgets.dart';
import 'term_bookmark.dart';
import 'vocabulary.dart';
import 'vocabulary_page.dart';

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
              .where((item) => !journal.isRevisitSkipped(revisitSkipKey(item), now))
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
    if (picks.isEmpty) {
      return _EmptyLane('這批能比較的完整新聞還不夠。可以先從精選試聽。', onReset);
    }
    final easy = lane == ListeningLane.easy;
    final caption = result.personalized
        ? (result.allFasterThanComfort
            ? '這批相對好跟上　·　舒適參考約每分鐘 ${result.baseline!.comfortWpm} 字'
            : '已依你近期首聽紀錄排序（${result.baseline!.sampleCount} 次／${result.baseline!.distinctArticles} 篇，參考約 ${result.baseline!.comfortWpm} 字/分）')
        : '${archive != null ? "當日" : "已載入"} ${result.ranked.length} 篇可比較　·　依${easy ? "易到難" : "難到易"}排列';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _PickHeader(
          easy ? '從好跟上的報導開始' : '試試更緊湊的報導',
          caption,
          detail: '只比較有足夠英文字幕和時間碼的新聞。語速以字幕字數和經過時間估算，包含停頓。個人化推薦僅在你開啟後，依本機帳號近期「原速、無提示、未重播」的答對紀錄計算參考語速，不會傳送給共用索引或推算檢定級數。',
          personalEnabled: journal.personalRecommendations,
          hasHistory: journal.firstListens.isNotEmpty,
          onTogglePersonal: (v) =>
              ref.read(editionProvider.notifier).setPersonalRecommendations(v),
          onClearHistory: () =>
              ref.read(editionProvider.notifier).clearPersonalHistory(),
        ),
        for (final (i, pick) in picks.take(8).indexed)
          _NewsChoice(pick, lead: i == 0),
      ],
    );
  }
}

class _PickHeader extends StatelessWidget {
  const _PickHeader(
    this.title,
    this.caption, {
    this.detail,
    this.personalEnabled,
    this.hasHistory = false,
    this.onTogglePersonal,
    this.onClearHistory,
  });
  final String title, caption;
  final String? detail;
  final bool? personalEnabled;
  final bool hasHistory;
  final ValueChanged<bool>? onTogglePersonal;
  final VoidCallback? onClearHistory;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 18),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: context
              .serif(25, height: 1.25)
              .copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 7),
        Row(
          children: [
            Expanded(child: Text(caption, style: context.meta)),
            if (detail != null)
              TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: const Text('怎麼挑選？'),
                    content: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(detail!),
                          if (personalEnabled != null &&
                              onTogglePersonal != null) ...[
                            const SizedBox(height: 12),
                            SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              title: const Text('個人化推薦'),
                              subtitle: const Text('僅使用本機此帳號的近期首聽紀錄'),
                              value: personalEnabled!,
                              onChanged: (v) {
                                onTogglePersonal!(v);
                                Navigator.pop(ctx);
                              },
                            ),
                          ],
                          if (hasHistory && onClearHistory != null)
                            Align(
                              alignment: Alignment.centerLeft,
                              child: TextButton(
                                onPressed: () {
                                  onClearHistory!();
                                  Navigator.pop(ctx);
                                },
                                child: const Text('清除個人推薦紀錄'),
                              ),
                            ),
                        ],
                      ),
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('知道了'),
                      ),
                    ],
                  ),
                ),
                child: const Text('怎麼挑選？'),
              ),
          ],
        ),
      ],
    ),
  );
}

class _NewsChoice extends ConsumerWidget {
  const _NewsChoice(this.pick, {required this.lead});
  final RankedNews pick;
  final bool lead;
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
          Text(
            a.story.title,
            style: context
                .serif(
                  lead
                      ? (wide ? 38 : 30)
                      : wide
                      ? 25
                      : 20,
                  height: 1.13,
                )
                .copyWith(fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }

  Widget _actions(BuildContext context, WidgetRef ref, VoidCallback play) {
    final a = pick.profile.article;
    final sample = pick.profile.sample;
    final ms = a.ends[sample.index] - a.starts[sample.index];
    return Wrap(
      spacing: 10,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        ListenButton(sample, name: '試聽 ${a.story.title}'),
        Text('試聽 ${(ms / 1000).round()} 秒', style: context.meta),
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
    void play() => openArticlePlayer(context, ref, a);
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
            if (!lead && !wide)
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
            if (lead)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  a.standfirst,
                  style: context.meta.copyWith(fontSize: 16),
                ),
              ),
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
                crossAxisAlignment: lead
                    ? CrossAxisAlignment.center
                    : CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: box.maxWidth * (lead ? .46 : .24),
                    child: cover,
                  ),
                  const SizedBox(width: 26),
                  Expanded(child: text),
                ],
              )
            else ...[
              if (lead) ...[cover, const SizedBox(height: 14)],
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
    final stats = RevisitStats.compute(ref.watch(editionProvider).firstListens);
    final statsLine = stats.hasData
        ? [
            if (stats.newTotal > 0)
              '新語境無提示 ${stats.newUnassisted}/${stats.newTotal} 次',
            if (stats.sameTotal > 0)
              '原句重聽無提示 ${stats.sameUnassisted}/${stats.sameTotal} 次',
          ].join('　／　')
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (statsLine != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(statsLine, style: context.meta),
          ),
        if (verified.isNotEmpty) ...[
          _PickHeader('新聞用法，在生活對話裡再聽一次', '先不看字聽 5–12 秒原音，按「沒聽清」可慢放與揭示雙語字幕。'),
          for (final item in verified.take(6))
            _VerifiedEcho(
              item,
              key: ValueKey('verified-${item.link.senseId}-${item.hit.clip.key}'),
            ),
        ],
        if (pairs.isNotEmpty) ...[
          _PickHeader(
            '這些說法，又聽到了',
            '在 ${pairs.length} 篇報導中，找到你練過的詞語。試試先聽再看原句。',
          ),
          for (final pair in pairs.take(8))
            _Echo(pair, key: ValueKey(pair.hit.clip.key + pair.term)),
        ],
        if (verified.isEmpty && pairs.isEmpty) ...[
          _PickHeader(
            seeds.isEmpty ? '先挑一個詞，換情境聽' : '這批新聞還沒遇到相同說法',
            seeds.isEmpty
                ? '收藏單字、片語或有詞語註解的句子，就能在其他新聞或隔日情境 Podcast 裡再聽一次。'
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
              trailing: TextButton(
                onPressed: () {
                  final mid = original.article.issue?.materialId ?? '';
                  final wpm = original.article.issue?.analysis?.pace?.wpm ?? 0;
                  if (mid.isNotEmpty) {
                    ref.read(editionProvider.notifier).recordFirstListen(
                      FirstListenRecord(
                        materialId: mid,
                        wpm: wpm,
                        correct: true,
                        assisted: false,
                        slowed: false,
                        replayed: false,
                        contextType: 'revisit_same',
                        atMs: DateTime.now().millisecondsSinceEpoch,
                      ),
                    );
                  }
                },
                child: const Text('原句已聽懂'),
              ),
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
  // 0: blind audio, 1: slowed 0.8x, 2: English revealed, 3: bilingual revealed
  int _stage = 0;
  bool _done = false;

  void _stepUnclear() {
    if (_stage == 0) {
      ref.play(widget.item.hit);
      if (ref.read(practiceProvider.exists)) {
        final cur = ref.read(practiceProvider);
        if (cur.speed > 0.85) {
          ref.read(practiceProvider.notifier).speed();
        }
      }
    }
    setState(() => _stage = (_stage + 1).clamp(0, 3));
  }

  void _markUnderstood() {
    final item = widget.item;
    final materialId = item.hit.article.issue?.materialId ?? '';
    final wpm = item.hit.article.issue?.analysis?.pace?.wpm ?? 0;
    if (materialId.isNotEmpty) {
      ref
          .read(editionProvider.notifier)
          .recordFirstListen(
            FirstListenRecord(
              materialId: materialId,
              wpm: wpm,
              correct: true,
              assisted: _stage >= 2,
              slowed: _stage >= 1,
              replayed: _stage >= 1,
              contextType: 'revisit_new',
              atMs: DateTime.now().millisecondsSinceEpoch,
            ),
          );
    }
    setState(() {
      _stage = 3;
      _done = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final skipKey = revisitSkipKey(widget.item);
    if (ref.watch(editionProvider).isRevisitSkipped(skipKey, DateTime.now())) {
      return const SizedBox.shrink();
    }
    final item = widget.item;
    final link = item.link;
    final hit = item.hit;
    final original = item.original;
    final revealed = _stage >= 2;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 12),
        Wrap(
          spacing: 10,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (revealed || widget.example)
              Text(
                link.term,
                style: context
                    .serif(28, height: 1.15)
                    .copyWith(fontWeight: FontWeight.w600),
              )
            else
              Text(
                '先聽情境對話，再揭曉目標說法',
                style: context.serif(20, height: 1.25),
              ),
            if (link.isSynthetic)
              Text('原創情境・合成語音', style: context.meta),
          ],
        ),
        if (link.scenarioZh.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text('情境：${link.scenarioZh}', style: context.meta),
          ),
        const SizedBox(height: 10),
        _Recording(hit, link.isSynthetic ? '情境對話' : '換個情境'),
        if (revealed) ...[
          Container(
            padding: const EdgeInsets.all(16),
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
                if (_stage >= 3) ...[
                  const SizedBox(height: 8),
                  Text(
                    hit.clip.line.chinese,
                    style: context.meta.copyWith(fontSize: 16),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    link.whySameUseZh,
                    style: TextStyle(color: context.ink.primary, height: 1.5),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 8),
          if (original != null && original.article.playable)
            _Recording(original, '回到新聞原句'),
        ],
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (_stage < 3)
              OutlinedButton(
                onPressed: _stepUnclear,
                child: Text(
                  switch (_stage) {
                    0 => '沒聽清（慢放 0.8×）',
                    1 => '沒聽清（看英文）',
                    _ => '看繁中與用法',
                  },
                ),
              ),
            if (!_done)
              TextButton.icon(
                onPressed: _markUnderstood,
                icon: const Icon(Icons.check_rounded, size: 18),
                label: const Text('聽懂了（新語境）'),
              )
            else
              Text('已記錄為新語境聽懂', style: context.meta),
            TextButton(
              onPressed: () {
                ref.stopNews();
                ref.read(editionProvider.notifier).skipRevisitToday(skipKey);
              },
              child: const Text('今天跳過'),
            ),
            TextButton.icon(
              onPressed: () => openArticlePlayer(
                context,
                ref,
                hit.article,
                index: hit.index,
              ),
              icon: const Icon(Icons.podcasts, size: 18),
              label: const Text('聽完整 Podcast'),
            ),
            if (original != null)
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

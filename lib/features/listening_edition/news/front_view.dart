import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/analytics/analytics_service.dart';
import '../../../core/db/account_database_providers.dart';
import '../../dictionary/dictionary_dependencies.dart';
import '../edition_view_model.dart';
import '../edition_widgets.dart';
import 'challenge_page.dart';
import 'news_catalog.dart';
import 'vocabulary_page.dart';
import 'news_widgets.dart';
import 'article_player_route.dart';
import 'daily_page.dart';
import 'daily_catalog.dart';
import 'daily_layout.dart';
import 'listening_guide.dart';
import 'listening_picks.dart';
import 'pick_view.dart';
import 'commuter_hero_card.dart';
import 'commuter_onboarding_card.dart';
import 'guest_sign_in_sheet.dart';
import 'shared_newsroom_client.dart';
import 'news_view_model.dart';
import '../../sync/firebase_sync_view_model.dart';

class FrontView extends ConsumerStatefulWidget {
  const FrontView(
    this.rows, {
    super.key,
    required this.select,
    required this.signedIn,
    this.habitBanner,
  });
  final List<DailyEntry> rows;
  final ValueChanged<int> select;
  final bool signedIn;
  final Widget? habitBanner;
  @override
  ConsumerState<FrontView> createState() => _FrontState();
}

class _FrontState extends ConsumerState<FrontView> with WidgetsBindingObserver {
  DateTime? selected;
  ListeningLane lane = ListeningLane.edition;
  void chooseLane(ListeningLane next) {
    if (lane == next) return;
    ref.stopNews();
    setState(() => lane = next);
  }

  int limit = 9;
  bool updating = false;
  bool _loggedGuestShowcase = false;
  Timer? _updates;
  String? error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _updates = Timer.periodic(const Duration(minutes: 15), (_) {
      if (mounted &&
          TickerMode.valuesOf(context).enabled &&
          ModalRoute.of(context)?.isCurrent == true &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        refresh();
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.signedIn) {
        ref
            .read(firebaseSyncViewModelProvider.notifier)
            .refreshCatalogIfStale();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        mounted &&
        TickerMode.valuesOf(context).enabled) {
      refresh();
    }
  }

  @override
  void dispose() {
    _updates?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> chooseDay(DateTime? day) async {
    if (updating) return;
    ref.stopNews();
    setState(() {
      updating = true;
      error = null;
    });
    try {
      if (day != null && widget.signedIn) {
        await ref.read(newsProvider.notifier).loadDay(day);
      }
      if (mounted) {
        setState(() {
          selected = day;
          lane = ListeningLane.edition;
          limit = 9;
        });
      }
    } catch (_) {
      if (mounted) setState(() => error = '這一期目前無法載入，請稍後再試。');
    } finally {
      if (mounted) setState(() => updating = false);
    }
  }

  Future<void> refresh({bool manual = false}) async {
    if (updating) return;
    setState(() {
      updating = true;
      error = null;
    });
    try {
      await ref.read(newsProvider.notifier).refresh();
      if (mounted && widget.signedIn && selected != null) {
        await ref.read(newsProvider.notifier).loadDay(selected!);
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => error = widget.rows.isEmpty
              ? '新聞暫時無法載入，請按更新重試。'
              : '新聞更新失敗，已保留目前的教材。',
        );
      }
    } finally {
      if (mounted) setState(() => updating = false);
    }
    if (mounted && widget.signedIn) {
      await ref
          .read(firebaseSyncViewModelProvider.notifier)
          .refreshCatalogIfStale(retryFailed: manual);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<String>(accountScopeProvider.select((s) => s.storageKey), (
      prev,
      next,
    ) {
      if (prev != null && prev != next) {
        ref.stopNews();
        if (mounted) {
          setState(() {
            lane = ListeningLane.edition;
            selected = null;
            error = null;
            limit = 9;
          });
        }
      }
    });
    final issue = IssueSelection(widget.rows, selected);
    final lead = issue.lead;
    final daily = dailyPicks(issue.practice, issue.day ?? DateTime.now());
    final article = lead?.article;
    final journal = ref.watch(editionProvider);
    final allArticles = widget.rows
        .map((r) => r.article)
        .whereType<Article>()
        .toList();
    VerifiedReencounter? bannerMatch;
    if (lead != null && lane == ListeningLane.edition && !issue.archive) {
      final scope = allArticles
          .where((a) => a.issue != null && a.playable)
          .toList();
      final words = ref.watch(savedDictionaryWordsProvider).asData?.value;
      final seeds = reviewSeeds(scope, journal, {
        if (words != null)
          for (final w in words)
            w.key: {for (final c in w.originalContexts) c.materialId},
      });
      final now = DateTime.now();
      bannerMatch = matchVerifiedRevisit(seeds, scope, now: now)
          .where(
            (m) =>
                m.fromSavedSeed &&
                !journal.firstListens.any(
                  (r) =>
                      r.contextType == 'revisit_new' &&
                      r.attemptKey ==
                          '${m.hit.article.issue!.materialId}/${m.hit.article.issue!.subtitleSha256}/${m.hit.index}',
                ) &&
                !journal.isRevisitSkipped(revisitSkipKey(m), now),
          )
          .firstOrNull;
    }
    final unavailable = ref.read(newsProvider.notifier).sharedUnavailable;
    final notice = error ?? (unavailable ? '新聞暫時無法載入，請按更新重試。' : null);
    final pairs =
        (issue.archive
                ? issue.practice
                : widget.rows.map((e) => e.article).whereType<Article>())
            .toList();
    final compared = pairs
        .where(
          (a) =>
              a.issue?.compare.isNotEmpty == true &&
              pairs.where(a.matchesPair).length == 1,
        )
        .firstOrNull;
    final dueCount = journal.saved
        .where(
          (key) =>
              RegExp(r'^(story-[-]?\d+-.+|vocab/)').hasMatch(key) &&
              journal.due(key, DateTime.now()),
        )
        .length;
    final teasers = widget.signedIn
        ? const <NewsTeaser>[]
        : ref.watch(publicNewsTeasersProvider);
    if (!widget.signedIn && !_loggedGuestShowcase && widget.rows.isNotEmpty) {
      _loggedGuestShowcase = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          ref
              .read(analyticsServiceProvider)
              .record(AnalyticsEvent.guestShowcaseView);
        }
      });
    }
    void promptSignIn() => showGuestSignInSheet(
      context,
      onSignIn: () => widget.select(6),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IssueBar(
          issue: issue,
          refresh: () => refresh(manual: true),
          busy: updating,
          archiveDays: widget.signedIn
              ? ref.read(newsProvider.notifier).archiveDays
              : const [],
          change: chooseDay,
        ),
        CommuterHeroCard(
          rows: widget.rows,
          signedIn: widget.signedIn,
          dueCount: dueCount,
          onOpenReview: () => widget.select(1),
          onSignIn: promptSignIn,
        ),
        if (widget.signedIn) ?widget.habitBanner,
        if (widget.signedIn && !journal.onboardingDone)
          const CommuterOnboardingCard(),
        if (lead != null) LaneBar(lane, chooseLane),
        if (bannerMatch != null)
          _RevisitBanner(
            bannerMatch,
            onListen: () => chooseLane(ListeningLane.revisit),
            onSkip: () {
              ref.stopNews();
              ref
                  .read(editionProvider.notifier)
                  .skipRevisitToday(revisitSkipKey(bannerMatch!));
            },
          ),
        if (notice != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Text(notice, style: context.meta),
          ),
        if (lead != null && lane != ListeningLane.edition)
          PickView(
            lane,
            widget.rows.map((r) => r.article).whereType<Article>().toList(),
            archive: issue.archive ? issue.practice : null,
            onReset: () => chooseLane(ListeningLane.edition),
          )
        else if (lead == null) ...[
          if (teasers.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text('今日新聞預告（登入免費聽）', style: context.serif(22)),
            ),
            for (final teaser in teasers) ...[
              const Divider(height: 1),
              ListTile(
                contentPadding: const EdgeInsets.symmetric(vertical: 8),
                title: Text(teaser.title, style: context.serif(20)),
                subtitle: Text(
                  [
                    teaser.category,
                    if (teaser.publisher.isNotEmpty) teaser.publisher,
                    if (teaser.wpm != null) '約 ${teaser.wpm} 字／分',
                    if (teaser.standfirst.isNotEmpty) teaser.standfirst,
                  ].join('　·　'),
                  style: context.meta,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: const Icon(Icons.lock_outline_rounded, size: 18),
                onTap: promptSignIn,
              ),
            ],
          ] else if (widget.signedIn)
            EmptyEdition(
              signedIn: widget.signedIn,
              select: widget.select,
              hasPodcast: widget.rows.any((e) => e.podcast),
            )
          else
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => widget.select(4),
                child: const Text('或先使用裝置上的個人教材'),
              ),
            ),
        ] else ...[
          if (lead.hasChallenge) _Lead(lead) else CatalogLead(lead),
          if (article != null && article.moments.isNotEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: GuideButton(
                article,
                onOpen: (h) =>
                    openArticlePlayer(context, ref, article, index: h.index),
              ),
            ),
          const SizedBox(height: 28),
          Divider(height: 1, thickness: 1.35, color: context.ink.textPrimary),
          WordFocus(
            issue.practice,
            widget.rows.map((r) => r.article).whereType<Article>().toList(),
            archive: issue.archive,
          ),
          if (daily.length == 3) DailyStrip(daily),
          if (compared != null && compared != article)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                icon: const Icon(Icons.compare_arrows_rounded),
                onPressed: () => pushNews(context, ref, ComparePage(compared)),
                label: Text(
                  '${compared.playable ? compared.pairLabel : "跨篇對讀"}　${compared.issue!.compare}',
                ),
              ),
            ),
          if (issue.remaining.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 22),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    issue.archive ? '同日報導' : '最新上架',
                    style: context.serif(24),
                  ),
                  Text(
                    issue.archive
                        ? 'ARCHIVE'
                        : 'LATEST   /   ${issue.remaining.length}',
                    style: context.meta.copyWith(letterSpacing: 2),
                  ),
                ],
              ),
            ),
            LayoutBuilder(
              builder: (context, box) {
                final count = box.maxWidth < 560 || context.largeType
                    ? 1
                    : box.maxWidth < 940 || issue.remaining.length == 2
                    ? 2
                    : 3;
                final width = (box.maxWidth - 24 * (count - 1)) / count;
                return Wrap(
                  spacing: 24,
                  runSpacing: 26,
                  children: [
                    for (final row in issue.remaining.take(limit))
                      SizedBox(
                        width: width,
                        child: row.hasChallenge
                            ? _StoryTile(row)
                            : CatalogTile(row),
                      ),
                  ],
                );
              },
            ),
            if (issue.remaining.length > limit)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: OutlinedButton(
                  onPressed: () => setState(() => limit += 9),
                  child: const Text('載入更多報導'),
                ),
              ),
          ],
        ],
      ],
    );
  }
}

class _RevisitBanner extends StatelessWidget {
  const _RevisitBanner(
    this.match, {
    required this.onListen,
    required this.onSkip,
  });
  final VerifiedReencounter match;
  final VoidCallback onListen;
  final VoidCallback onSkip;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 18),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: context.ink.activeSubtitle,
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 8,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Overline('隔日情境複習'),
              const SizedBox(height: 4),
              Text(
                match.link.scenarioZh.isNotEmpty
                    ? '你收藏的說法今天出現在「${match.link.scenarioZh}」'
                    : '你收藏的說法有新的情境對話可以盲聽',
                style: context.meta.copyWith(
                  color: context.ink.textPrimary,
                  fontSize: 15,
                ),
              ),
            ],
          ),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              OutlinedButton.icon(
                icon: const Icon(Icons.headphones_rounded, size: 17),
                label: const Text('前往盲聽'),
                onPressed: onListen,
              ),
              TextButton(onPressed: onSkip, child: const Text('今天跳過')),
            ],
          ),
        ],
      ),
    );
  }
}

class _Lead extends ConsumerWidget {
  const _Lead(this.row);
  final DailyEntry row;
  Article get a => row.article!;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final index = ref.watch(editionProvider.select((s) => s.start(a.story)));
    final profile = ListeningProfile.measure(a);
    void listen() =>
        openArticlePlayer(context, ref, a, index: a.playable ? index : null);
    return LayoutBuilder(
      builder: (context, box) {
        final stacked = box.maxWidth < 740 || context.largeType;
        final size =
            (a.story.title.length > 54 ? .78 : 1.0) *
            (stacked
                ? (box.maxWidth * .095).clamp(28.0, 40.0)
                : (box.maxWidth * .049).clamp(42.0, 63.0));
        final art = InkWell(
          onTap: listen,
          excludeFromSemantics: true,
          child: Cover(a, ratio: stacked ? 2.05 : 1.68),
        );
        final copy = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Overline(
              a.issue == null
                  ? '本期焦點　 /　 科技與社會'
                  : '${a.publisher}　 /　 ${a.duration}${profile == null ? '' : '　 /　 約 ${profile.wpm} 字／分'}',
            ),
            SizedBox(height: stacked ? 14 : 20),
            InkWell(
              onTap: listen,
              child: Text(
                a.story.title,
                style: context
                    .serif(size, height: 1.06)
                    .copyWith(
                      fontWeight: FontWeight.w600,
                      letterSpacing: -.034 * size,
                    ),
              ),
            ),
            const SizedBox(height: 14),
            Text(
              a.standfirst,
              style: TextStyle(
                fontSize: stacked ? 16 : 19,
                color: context.ink.textSecondary,
                height: 1.55,
              ),
            ),
            SizedBox(height: stacked ? 12 : 20),
            Wrap(
              spacing: 12,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                ActionButton(
                  !a.playable
                      ? '閱讀雙語稿'
                      : index > 0
                      ? '繼續聽 ${clock(a.starts[index])}'
                      : '聽完整報導',
                  a.playable
                      ? Icons.play_arrow_rounded
                      : Icons.menu_book_outlined,
                  listen,
                ),
                if (profile != null) NewsSample(profile),
                SaveButton(a.story.key),
              ],
            ),
          ],
        );
        if (stacked) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [art, const SizedBox(height: 14), copy],
          );
        }
        return Row(
          children: [
            Expanded(flex: 46, child: copy),
            SizedBox(width: box.maxWidth * .035),
            Expanded(flex: 54, child: art),
          ],
        );
      },
    );
  }
}

class _StoryTile extends ConsumerWidget {
  const _StoryTile(this.row);
  final DailyEntry row;
  Article get a => row.article!;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final j = ref.watch(editionProvider);
    final s = a.story;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: () => openRecording(context, ref, row),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Cover(a, ratio: a.issue == null ? 1.64 : 16 / 9),
              const SizedBox(height: 14),
              Text(
                '${a.issue?.issuedAt == null ? '' : shortDate(a.issue!.issuedAt!)}${s.category}　/　${a.publisher.isEmpty ? "" : "${a.publisher}　/　"}${a.duration}${j.progress.containsKey(s.key) ? "　·　續聽 ${clock(a.starts[j.start(s)])}" : ""}',
                style: context.meta.copyWith(
                  color: context.ink.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              Text(s.title, style: context.serif(24, height: 1.15)),
              const SizedBox(height: 6),
              Text(a.standfirst, style: context.meta.copyWith(fontSize: 15)),
            ],
          ),
        ),
        Row(
          children: [
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => pushNews(context, ref, ChallengePage(a)),
                  icon: Icon(
                    j.done.contains(s.key)
                        ? Icons.check_circle_outline
                        : Icons.play_circle_outline_rounded,
                    size: 18,
                  ),
                  label: Text(j.done.contains(s.key) ? '再挑戰' : '一句挑戰'),
                ),
              ),
            ),
            if (a.moments.isNotEmpty)
              GuideButton(
                a,
                onOpen: (hit) => openArticlePlayer(
                  context,
                  ref,
                  hit.article,
                  index: hit.index,
                ),
              ),
            SaveButton(s.key),
          ],
        ),
        if (a.notes.isNotEmpty)
          Align(alignment: Alignment.centerLeft, child: VocabularyLink(a)),
      ],
    );
  }
}

class ArticleRow extends ConsumerWidget {
  const ArticleRow(this.a, {super.key});
  final Article a;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = a.story;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () => openArticlePlayer(context, ref, a),
            child: Text(s.title, style: context.serif(32)),
          ),
          const SizedBox(height: 8),
          Text(a.standfirst, style: context.meta.copyWith(fontSize: 16)),
          const SizedBox(height: 12),
          Text(
            '${a.duration}　/　${s.lines.length} 段字幕　/　${a.playable ? "原音配對" : "純字幕"}',
            style: context.meta,
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            children: [
              ActionButton(
                readingLabel(a),
                Icons.subject,
                () => openArticlePlayer(context, ref, a),
              ),
              if (a.moments.isNotEmpty)
                GuideButton(
                  a,
                  onOpen: (hit) => openArticlePlayer(
                    context,
                    ref,
                    hit.article,
                    index: hit.index,
                  ),
                ),
              VocabularyLink(a),
              if (a.feature != null)
                TextButton(
                  onPressed: () => pushNews(context, ref, ChallengePage(a)),
                  child: const Text('一句挑戰'),
                ),
              SaveButton(s.key),
            ],
          ),
        ],
      ),
    );
  }
}

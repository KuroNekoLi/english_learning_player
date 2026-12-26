import 'dart:math' as math;

import '../edition_view_model.dart';
import 'news_catalog.dart';
import 'vocabulary.dart';

enum ListeningLane {
  edition('精選'),
  easy('輕鬆聽'),
  stretch('想挑戰'),
  revisit('溫故知新');

  const ListeningLane(this.title);
  final String title;
}

final _token = RegExp(r"[a-z0-9]+(?:['-][a-z0-9]+)*");
List<String> _words(String text) => _token
    .allMatches(text.toLowerCase().replaceAll('’', "'"))
    .map((m) => m[0]!)
    .toList();
final _end = RegExp(r'''[.!?]+["'”’)]*(?:\s+|$)''');
final _title = RegExp(
  r'\b(Mr|Mrs|Ms|Dr|Prof|St|U\.S|U\.K)\.',
  caseSensitive: false,
);

/// Compute pace over the subtitle span, including pauses. Do not extrapolate
/// from cue count, isolated highlights, or incomplete/misaligned transcripts.
class ListeningProfile {
  ListeningProfile._(
    this.article,
    this.wpm,
    this.sentenceWords,
    this.tokens,
    this.sample, {
    this.multiClauseRatio,
    this.lexiconKnownShare,
    this.fromServerAnalysis = false,
  });
  final Article article;
  final int wpm;
  final double sentenceWords;
  final List<String> tokens;
  final Hit sample;
  PreviewAnalysis? get window {
    final span = article.issue?.analysis?.preview;
    if (span == null ||
        span.firstCue != sample.index ||
        span.lastCue >= article.ends.length ||
        span.firstCue == span.lastCue ||
        article.starts[span.firstCue] != span.startMs ||
        article.ends[span.lastCue] != span.endMs ||
        span.durationMs < 5000 ||
        (article.previewRecording == null &&
            article.story.cloudMaterialId == null)) {
      return null;
    }
    return span;
  }

  int get previewMs =>
      window?.durationMs ??
      article.ends[sample.index] - article.starts[sample.index];
  final double? multiClauseRatio;
  final double? lexiconKnownShare;
  final bool fromServerAnalysis;

  static List<int> _usableSamples(Article a) {
    final lines = a.story.lines;
    var covered = 0, previous = 0;
    final samples = <int>[];
    for (final (i, line) in lines.indexed) {
      final start = a.starts[i], end = a.ends[i];
      if (start < 0 ||
          end <= start ||
          (i > 0 && start < a.starts[i - 1]) ||
          line.english.trim().isEmpty ||
          end < previous) {
        return [];
      }
      covered += end - math.max(previous, start);
      previous = end;
      if (end - start >= 1800 &&
          end - start <= 12000 &&
          line.chinese.isNotEmpty) {
        samples.add(i);
      }
    }
    final duration = a.ends.last - a.starts.first;
    if (duration < 20000 || covered < duration * .70) {
      return [];
    }
    return samples;
  }

  static ListeningProfile? measure(Article a) {
    final lines = a.story.lines;
    if (!a.playable ||
        a.podcast ||
        a.issue == null ||
        lines.length < 3 ||
        a.starts.length != lines.length ||
        a.ends.length != lines.length) {
      return null;
    }
    final samples = _usableSamples(a);
    if (samples.isEmpty) return null;
    final analysis = a.issue!.analysis;
    final text = lines.map((l) => l.english).join(' ');
    final tokens = _words(text);
    final duration = a.ends.last - a.starts.first;
    final pace =
        analysis?.pace?.wpm ?? (tokens.length * 60000 / duration).round();
    if (tokens.length < 40 || pace < 55 || pace > 320) return null;
    double? sentenceWords = analysis?.sentences?.meanWords;
    if (sentenceWords == null) {
      final sentences = text
          .replaceAll(_title, 'title')
          .split(_end)
          .where((s) => s.trim().isNotEmpty)
          .length;
      if (sentences < 3) return null;
      sentenceWords = tokens.length / sentences;
    }
    final previewCue = analysis?.preview?.firstCue;
    final preferred = <int>[
      if (previewCue != null && previewCue < lines.length) previewCue,
      ...a.moments,
      a.target,
      ...samples,
    ];
    final range = analysis?.preview;
    final sample =
        range != null &&
            range.lastCue < lines.length &&
            range.firstCue < range.lastCue &&
            range.durationMs >= 5000 &&
            a.starts[range.firstCue] == range.startMs &&
            a.ends[range.lastCue] == range.endMs &&
            (a.previewRecording != null || a.story.cloudMaterialId != null)
        ? range.firstCue
        : preferred.firstWhere(samples.contains);
    return ListeningProfile._(
      a,
      pace,
      sentenceWords,
      tokens,
      (article: a, index: sample),
      multiClauseRatio: analysis?.syntax?.multiClauseRatio,
      lexiconKnownShare: analysis?.vocabulary?.knownShare,
      fromServerAnalysis:
          analysis != null &&
          (analysis.pace != null || analysis.sentences != null),
    );
  }
}

typedef RankedNews = ({
  ListeningProfile profile,
  double difficulty,
  double repeated,
  List<String> reasons,
});

/// Relative ordering within the loaded issue pool. A repeat is a word in at
/// least two other reports, not a claim about the listener's vocabulary.
List<RankedNews> rankNews(Iterable<Article> articles) {
  final profiles = articles
      .map(ListeningProfile.measure)
      .whereType<ListeningProfile>()
      .toList();
  final counts = <String, int>{};
  for (final p in profiles) {
    for (final word in p.tokens.toSet()) {
      counts[word] = (counts[word] ?? 0) + 1;
    }
  }
  final minimum = math.min(3, profiles.length);
  final repeated = {
    for (final p in profiles)
      p: p.tokens.where((w) => counts[w]! >= minimum).length / p.tokens.length,
  };
  double difficulty(ListeningProfile p) =>
      .50 * p.wpm / 60 + .30 * p.sentenceWords / 10 + .20 * (1 - repeated[p]!);

  final scored = <RankedNews>[
    for (final p in profiles)
      (
        profile: p,
        repeated: repeated[p]!,
        difficulty: difficulty(p),
        reasons: ['約每分鐘 ${p.wpm} 字', '平均每句 ${p.sentenceWords.round()} 字'],
      ),
  ];
  scored.sort((a, b) => a.difficulty.compareTo(b.difficulty));
  return scored;
}

/// Learner-specific baseline derived strictly from >= 5 unassisted normal-speed
/// first-listen records across >= 3 distinct news articles.
class ComfortBaseline {
  const ComfortBaseline({
    required this.comfortWpm,
    required this.sampleCount,
    required this.distinctArticles,
  });
  final int comfortWpm;
  final int sampleCount;
  final int distinctArticles;

  static ComfortBaseline? compute(List<FirstListenRecord> records) {
    final valid = records
        .where((r) => r.isValidComfortSample)
        .take(30)
        .toList();
    final materials = valid.map((r) => r.materialId).toSet();
    if (valid.length < 5 || materials.length < 3) return null;
    final wpms = valid.map((r) => r.wpm).toList()..sort();
    final mid = wpms.length ~/ 2;
    final median = wpms.length.isOdd
        ? wpms[mid]
        : ((wpms[mid - 1] + wpms[mid]) / 2).round();
    return ComfortBaseline(
      comfortWpm: median,
      sampleCount: valid.length,
      distinctArticles: materials.length,
    );
  }
}

class PersonalRanking {
  const PersonalRanking({
    required this.easy,
    required this.stretch,
    required this.ranked,
    required this.personalized,
    required this.allFasterThanComfort,
    this.baseline,
  });
  final List<RankedNews> easy;
  final List<RankedNews> stretch;
  final List<RankedNews> ranked;
  final bool personalized;
  final bool allFasterThanComfort;
  final ComfortBaseline? baseline;
}

int _stableCompare(ListeningProfile a, ListeningProfile b) {
  final completenessA =
      (a.article.issue?.analysis != null ? 1 : 0) +
      (a.article.feature != null ? 1 : 0);
  final completenessB =
      (b.article.issue?.analysis != null ? 1 : 0) +
      (b.article.feature != null ? 1 : 0);
  if (completenessA != completenessB) {
    return completenessB.compareTo(completenessA);
  }
  final dateA = a.article.issue?.issuedAt?.millisecondsSinceEpoch ?? 0;
  final dateB = b.article.issue?.issuedAt?.millisecondsSinceEpoch ?? 0;
  if (dateA != dateB) return dateB.compareTo(dateA);
  final idA = a.article.issue?.materialId ?? '${a.article.id}';
  final idB = b.article.issue?.materialId ?? '${b.article.id}';
  return idA.compareTo(idB);
}

PersonalRanking personalRankNews(
  Iterable<Article> articles,
  Journal journal, {
  Set<String> knownTerms = const {},
}) {
  final baseRanked = rankNews(articles);
  final baseline = journal.personalRecommendations
      ? ComfortBaseline.compute(journal.firstListens)
      : null;
  if (!journal.personalRecommendations ||
      baseline == null ||
      baseRanked.length < 2) {
    return PersonalRanking(
      easy: laneNews(baseRanked, ListeningLane.easy),
      stretch: laneNews(baseRanked, ListeningLane.stretch),
      ranked: baseRanked,
      personalized: false,
      allFasterThanComfort: false,
      baseline: baseline,
    );
  }

  final known = knownTerms.map((w) => w.toLowerCase()).toSet();
  final comfort = baseline.comfortWpm;
  final allFaster = baseRanked.every((r) => r.profile.wpm > comfort + 8);

  double knownRatio(ListeningProfile p) {
    if (known.isEmpty || p.tokens.isEmpty) return 0;
    return p.tokens.where(known.contains).length / p.tokens.length;
  }

  // Easy: near/below comfort pace, shorter sentences, more known words, fewer multi-clauses.
  double easyScore(RankedNews r) {
    final p = r.profile;
    final delta = (p.wpm - comfort * .93) / comfort;
    final pacePenalty = delta.abs() * (delta > 0 ? 7 : 4);
    final sentPenalty = (p.sentenceWords - 12.0) / 8.0;
    final clausePenalty = (p.multiClauseRatio ?? 0.3) * 1.2;
    final knownBonus = known.isEmpty ? 0.0 : knownRatio(p) * 1.5;
    final rarePenalty = p.lexiconKnownShare == null
        ? 0
        : .45 * (1 - p.lexiconKnownShare!);
    return pacePenalty +
        0.45 * sentPenalty +
        0.35 * clausePenalty +
        rarePenalty -
        knownBonus;
  }

  // Stretch: gently elevate ONE dimension (~+10% pace, keeping sentence/clause manageable).
  final targetStretchWpm = comfort * 1.10;
  double stretchScore(RankedNews r) {
    final p = r.profile;
    final paceGap = (p.wpm - targetStretchWpm).abs() / 22.0;
    final tooSlowPenalty = p.wpm < comfort - 5 ? 1.5 : 0.0;
    final tooHardPenalty = p.wpm > comfort * 1.45 ? 1.2 : 0.0;
    final sentControl = math.max(0.0, p.sentenceWords - 16.0) / 10.0;
    final clauseGentle = (p.multiClauseRatio ?? 0.3) > 0.6 ? 0.6 : 0.0;
    return paceGap +
        tooSlowPenalty +
        tooHardPenalty +
        0.4 * sentControl +
        clauseGentle;
  }

  List<String> buildEasyReasons(RankedNews r) {
    final p = r.profile;
    final diff = p.wpm - comfort;
    final reasons = <String>[
      if (diff <= -8)
        '約每分鐘 ${p.wpm} 字，比參考語速慢 ${-diff} 字'
      else if (diff.abs() < 8)
        '約每分鐘 ${p.wpm} 字，接近你最近聽懂的語速'
      else
        '約每分鐘 ${p.wpm} 字（這批相對好跟上）',
    ];
    if (known.isNotEmpty && knownRatio(p) >= 0.08) {
      reasons.add('包含多個你已練過的詞語');
    } else if (p.multiClauseRatio != null && p.multiClauseRatio! <= 0.32) {
      reasons.add('多子句較少，句構好跟上');
    } else {
      reasons.add('平均每句 ${p.sentenceWords.round()} 字');
    }
    return reasons.take(2).toList();
  }

  List<String> buildStretchReasons(RankedNews r) {
    final p = r.profile;
    final pct = ((p.wpm - comfort) * 100 / comfort).round();
    final reasons = <String>[
      if (pct >= 4 && pct <= 22)
        '比舒適語速快約 $pct%，適合小幅挑戰'
      else
        '約每分鐘 ${p.wpm} 字，${pct == 0
            ? "接近參考語速"
            : pct > 0
            ? "比參考快 $pct%"
            : "比參考慢 ${-pct}%"}',
    ];
    if (p.multiClauseRatio != null && p.multiClauseRatio! <= 0.45) {
      reasons.add('句構負荷維持在可理解範圍');
    } else {
      reasons.add('平均每句 ${p.sentenceWords.round()} 字');
    }
    return reasons.take(2).toList();
  }

  final sortedEasy = [...baseRanked]
    ..sort((a, b) {
      final cmp = easyScore(a).compareTo(easyScore(b));
      return cmp != 0 ? cmp : _stableCompare(a.profile, b.profile);
    });
  final within = sortedEasy
      .where((r) => r.profile.wpm <= comfort * 1.035)
      .toList();
  final easyItems = (within.isNotEmpty ? within : sortedEasy.take(1))
      .map(
        (r) => (
          profile: r.profile,
          difficulty: r.difficulty,
          repeated: r.repeated,
          reasons: buildEasyReasons(r),
        ),
      )
      .toList();
  final easyIds = easyItems.map((r) => r.profile.article.id).toSet();

  final stretchPool =
      baseRanked
          .where(
            (r) =>
                !easyIds.contains(r.profile.article.id) &&
                r.profile.wpm <= comfort * 1.35,
          )
          .toList()
        ..sort((a, b) {
          final cmp = stretchScore(a).compareTo(stretchScore(b));
          return cmp != 0 ? cmp : _stableCompare(a.profile, b.profile);
        });
  final stretchItems = stretchPool
      .map(
        (r) => (
          profile: r.profile,
          difficulty: r.difficulty,
          repeated: r.repeated,
          reasons: buildStretchReasons(r),
        ),
      )
      .toList();

  return PersonalRanking(
    easy: easyItems,
    stretch: stretchItems,
    ranked: [...easyItems, ...stretchItems],
    personalized: true,
    allFasterThanComfort: allFaster,
    baseline: baseline,
  );
}

List<RankedNews> laneNews(List<RankedNews> ranked, ListeningLane lane) {
  if (ranked.length < 2 || ranked.first.difficulty == ranked.last.difficulty) {
    return [];
  }
  // Split near the median, without putting identical scores on both sides.
  var split = 1;
  var imbalance = ranked.length;
  for (var i = 1; i < ranked.length; i++) {
    final gap = (ranked.length - i * 2).abs();
    if (gap < imbalance && ranked[i - 1].difficulty < ranked[i].difficulty) {
      split = i;
      imbalance = gap;
    }
  }
  return lane == ListeningLane.easy
      ? ranked.sublist(0, split)
      : ranked.sublist(split).reversed.toList();
}

typedef Reencounter = ({String term, Hit hit, Hit? original, int offset});
typedef ReviewSeed = ({String term, Hit? original, Set<String> sourceIds});

/// A saved item can come from a vocabulary annotation, a missed sentence,
/// or the local dictionary. Never copy personal example sentences to the feed.
List<ReviewSeed> reviewSeeds(
  Iterable<Article> items,
  Journal j,
  Map<String, Set<String>> dictionary,
) {
  final result = <ReviewSeed>[];
  for (final a in items) {
    for (final note in a.notes) {
      final use = WordUse(a, note);
      if (j.saved.contains(use.key) || j.saved.contains(use.hit.clip.key)) {
        result.add((term: use.term, original: use.hit, sourceIds: <String>{}));
      }
    }
  }
  for (final entry in dictionary.entries) {
    if (entry.key.trim().length >= 3) {
      result.add((term: entry.key, original: null, sourceIds: entry.value));
    }
  }
  return result;
}

bool _independent(ReviewSeed seed, Article article, String sentence) {
  if (seed.sourceIds.contains(article.issue?.materialId)) return false;
  final original = seed.original;
  if (original == null) return true;
  final a = original.article;
  if (a.id == article.id ||
      (a.video.isNotEmpty && a.video == article.video) ||
      (a.issue?.materialId.isNotEmpty == true &&
          a.issue?.materialId == article.issue?.materialId) ||
      (a.issue?.audioSha256.isNotEmpty == true &&
          a.issue?.audioSha256 == article.issue?.audioSha256)) {
    return false;
  }
  return _words(original.clip.line.english).join(' ') !=
      _words(sentence).join(' ');
}

typedef _Candidate = ({ReviewSeed seed, List<String> words});

Reencounter? _matchArticle(
  Article a,
  Map<String, List<_Candidate>> byFirst,
  Set<String> used,
) {
  Reencounter? best;
  for (final (index, line) in a.story.lines.indexed) {
    if (line.chinese.isEmpty) continue;
    final normalized = line.english.toLowerCase().replaceAll('’', "'");
    final words = _token.allMatches(normalized).toList();
    for (final (pos, word) in words.indexed) {
      final choices = byFirst[word[0]];
      if (choices == null) continue;
      for (final candidate in choices) {
        final seed = candidate.seed;
        final phrase = candidate.words;
        if (pos + phrase.length > words.length ||
            used.contains(seed.term.toLowerCase()) ||
            (best != null && best.term.length >= seed.term.length) ||
            !_independent(seed, a, line.english)) {
          continue;
        }
        final last = words[pos + phrase.length - 1];
        if (normalized.substring(word.start, last.end) == phrase.join(' ')) {
          best = (
            offset: word.start,
            term: seed.term,
            hit: (article: a, index: index),
            original: seed.original,
          );
        }
      }
    }
  }
  return best;
}

List<Reencounter> matchReview(
  List<ReviewSeed> seeds,
  Iterable<Article> articles,
) {
  final byFirst = <String, List<_Candidate>>{};
  for (final seed in seeds) {
    final words = _words(seed.term);
    if (words.isEmpty ||
        words.join(' ') !=
            seed.term.trim().toLowerCase().replaceAll('’', "'")) {
      continue;
    }
    (byFirst[words.first] ??= []).add((seed: seed, words: words));
  }
  if (byFirst.isEmpty) return [];
  final found = <Reencounter>[];
  final used = <String>{};
  for (final a in articles) {
    if (!a.playable || a.issue == null || a.podcast) continue;
    final best = _matchArticle(a, byFirst, used);
    if (best != null) {
      used.add(best.term.toLowerCase());
      found.add(best);
    }
  }
  return found;
}

/// Show an actual pair before the first bookmark. Label it as an example.
Reencounter? firstPair(List<Article> items, Iterable<Article> targets) {
  final seeds = [
    for (final a in items)
      for (final note in a.notes)
        if (note.term.length >= 5 && note.term.length <= 32)
          (
            term: note.term,
            original: (article: a, index: note.index),
            sourceIds: <String>{},
          ),
  ];
  return matchReview(seeds, targets).firstOrNull;
}

typedef VerifiedReencounter = ({
  ReviewLink link,
  Hit hit,
  Hit? original,
  int offset,
  bool fromSavedSeed,
});

/// Matches verified cross-recording links (including Muse situational Podcasts).
/// Strictly re-validates source materialId + audioSha256 + subtitleSha256 + cue
/// bounds + exactSpan verbatim presence so stale/deleted sources immediately drop.
List<VerifiedReencounter> matchVerifiedRevisit(
  List<ReviewSeed> seeds,
  Iterable<Article> articles, {
  DateTime? now,
  bool includeExamples = false,
}) {
  final currentNow = (now ?? DateTime.now()).toUtc();
  final byMaterialId = <String, Article>{
    for (final a in articles)
      if (a.issue != null && a.issue!.materialId.isNotEmpty)
        a.issue!.materialId: a,
  };

  final results = <VerifiedReencounter>[];
  final seen = <String>{};

  for (final target in articles) {
    final links = target.issue?.reviewLinks ?? const <ReviewLink>[];
    if (!target.playable || links.isEmpty) continue;
    for (final link in links) {
      if (!link.verified) continue;
      if (link.availableFrom != null &&
          link.availableFrom!.isAfter(currentNow)) {
        continue;
      }
      final source = byMaterialId[link.sourceMaterialId];
      if (source == null || source.issue == null) continue;
      if (source.issue!.audioSha256 != link.sourceAudioSha256 ||
          source.issue!.subtitleSha256 != link.sourceSubtitleSha256) {
        continue;
      }
      if (link.sourceCue >= source.story.lines.length ||
          link.targetCue >= target.story.lines.length) {
        continue;
      }
      final targetLine = target.story.lines[link.targetCue];
      if (targetLine.chinese.isEmpty) continue;
      final offset = targetLine.english.toLowerCase().indexOf(
        link.exactSpan.toLowerCase(),
      );
      if (offset < 0) continue;
      final matchedSaved = seeds.any(
        (s) =>
            s.term.trim().toLowerCase() == link.term.trim().toLowerCase() &&
            ((s.original == null &&
                    s.sourceIds.contains(link.sourceMaterialId)) ||
                (s.original?.article.issue?.materialId ==
                        link.sourceMaterialId &&
                    s.original?.article.issue?.subtitleSha256 ==
                        link.sourceSubtitleSha256 &&
                    s.original?.index == link.sourceCue)),
      );
      if (!matchedSaved && !includeExamples) continue;
      final key = '${target.id}:${link.targetCue}:${link.senseId}';
      if (!seen.add(key)) continue;
      results.add((
        link: link,
        hit: (article: target, index: link.targetCue),
        original: (article: source, index: link.sourceCue),
        offset: offset,
        fromSavedSeed: matchedSaved,
      ));
    }
  }
  results.sort((a, b) {
    final savedCmp = (b.fromSavedSeed ? 1 : 0).compareTo(
      a.fromSavedSeed ? 1 : 0,
    );
    return savedCmp != 0 ? savedCmp : a.link.term.compareTo(b.link.term);
  });
  return results;
}

/// Separate factual accuracy metrics for new-context revisits vs same-sentence
/// replays, kept isolated from general `news` baseline records.
class RevisitStats {
  const RevisitStats({
    required this.newTotal,
    required this.newUnassisted,
    required this.sameTotal,
    required this.sameUnassisted,
  });
  final int newTotal, newUnassisted, sameTotal, sameUnassisted;
  bool get hasData => newTotal > 0 || sameTotal > 0;

  static RevisitStats compute(List<FirstListenRecord> records) {
    var newTotal = 0, newUnassisted = 0, sameTotal = 0, sameUnassisted = 0;
    for (final r in records) {
      if (r.contextType == 'revisit_new') {
        newTotal++;
        if (r.correct && !r.assisted && !r.slowed && !r.replayed) {
          newUnassisted++;
        }
      } else if (r.contextType == 'revisit_same') {
        sameTotal++;
        if (r.correct && !r.assisted && !r.slowed && !r.replayed) {
          sameUnassisted++;
        }
      }
    }
    return RevisitStats(
      newTotal: newTotal,
      newUnassisted: newUnassisted,
      sameTotal: sameTotal,
      sameUnassisted: sameUnassisted,
    );
  }
}

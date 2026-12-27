import 'listening_picks.dart';
import 'news_catalog.dart';

typedef DailyMoment = ({Hit? news, Hit scene, String phrase, String meaning});

int clipSeconds(Hit h) =>
    ((h.article.ends[h.index] - h.article.starts[h.index]) / 1000).ceil();

/// Includes time to read, answer, and replay the question once. This is a
/// planning estimate, never an input to listening credit.
int momentSeconds(DailyMoment m) =>
    (m.news == null ? 0 : clipSeconds(m.news!)) + 2 * clipSeconds(m.scene) + 55;

List<DailyMoment> dailyLesson(
  List<Article> articles, {
  required bool signedIn,
  required String pace,
  required int minutes,
  DateTime? now,
}) {
  final available = articles
      .where((a) => a.playable && (signedIn || a.podcast))
      .toList();
  final episodes = available.where((a) => a.podcast).toList()
    ..sort(
      (a, b) => (b.issue?.issuedAt?.millisecondsSinceEpoch ?? 0).compareTo(
        a.issue?.issuedAt?.millisecondsSinceEpoch ?? 0,
      ),
    );
  final links = signedIn
      ? matchVerifiedRevisit(
          const [],
          available,
          includeExamples: true,
          now: now,
        )
      : const <VerifiedReencounter>[];
  for (final episode in episodes) {
    final paired =
        links
            .where(
              (m) =>
                  m.hit.article == episode &&
                  m.original != null &&
                  !m.original!.article.podcast &&
                  m.original!.clip.line.english.toLowerCase().contains(
                    m.link.exactSpan.toLowerCase(),
                  ),
            )
            .toList()
          ..sort((a, b) {
            int? speed(VerifiedReencounter m) =>
                m.original!.article.issue?.analysis?.pace?.wpm;
            final x = speed(a), y = speed(b);
            if (pace != 'balanced' && x != y) {
              if (x == null) return 1;
              if (y == null) return -1;
              return pace == 'easy' ? x.compareTo(y) : y.compareTo(x);
            }
            return a.hit.index.compareTo(b.hit.index);
          });
    final plan = _withinBudget(
      paired.map(
        (m) => (
          news: m.original,
          scene: m.hit,
          phrase: m.link.exactSpan,
          meaning: m.link.whySameUseZh,
        ),
      ),
      minutes,
    );
    if (plan.isNotEmpty) return plan;
  }
  // A missing or expired link cannot be used to imply a news connection.
  for (final a in [...episodes, ...available.where((a) => !a.podcast)]) {
    final ordered = a.story.lines.indexed.toList()
      ..sort((x, y) {
        final a = x.$2.phrase.contains(' '), b = y.$2.phrase.contains(' ');
        return a == b
            ? x.$1.compareTo(y.$1)
            : a
            ? -1
            : 1;
      });
    final plan = _withinBudget([
      for (final (i, line) in ordered)
        if (line.phrase.isNotEmpty &&
            line.chinese.isNotEmpty &&
            line.english.toLowerCase().contains(line.phrase.toLowerCase()))
          (
            news: null,
            scene: (article: a, index: i),
            phrase: line.phrase,
            meaning: line.note,
          ),
    ], minutes);
    if (plan.isNotEmpty) return plan;
  }
  return const [];
}

List<DailyMoment> _withinBudget(Iterable<DailyMoment> candidates, int minutes) {
  final result = <DailyMoment>[];
  var left = minutes * 60;
  for (final m in candidates) {
    final seconds = momentSeconds(m);
    if (seconds > left ||
        clipSeconds(m.scene) <= 0 ||
        (m.news != null && clipSeconds(m.news!) <= 0) ||
        result.any(
          (p) =>
              p.scene == m.scene ||
              p.phrase.toLowerCase() == m.phrase.toLowerCase(),
        )) {
      continue;
    }
    result.add(m);
    left -= seconds;
    if (result.length == 3) break;
  }
  return List.unmodifiable(result);
}

/// Translation choices are taken verbatim from distinct cues of this recording.
List<String> listeningChoices(Hit hit) {
  final lines = hit.article.story.lines;
  final answer = hit.clip.line.chinese.trim();
  final choices = <String>{answer};
  for (var n = 1; n < lines.length && choices.length < 3; n++) {
    final other = lines[(hit.index + n) % lines.length].chinese.trim();
    if (other.isNotEmpty && other.length <= 88) choices.add(other);
  }
  final out = choices.toList();
  out.insert((hit.index + hit.article.id) % choices.length, out.removeAt(0));
  return out;
}

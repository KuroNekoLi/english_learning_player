import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'news_catalog.dart';

/// One use in a specific recording, independent of the issue's repack date.
class WordUse {
  WordUse(this.article, this.note);
  final Article article;
  final CueNote note;
  String get term => note.term;
  Hit get hit => (article: article, index: note.index);
  bool get phrase => term.contains(' ');
  String get gloss {
    final value = note.meaning;
    if (!value.startsWith('$term ')) return value;
    final rest = value.substring(term.length).trim();
    return RegExp(r'^[\u3400-\u9fff]').hasMatch(rest) ? rest : value;
  }

  late final String key = _key();

  String _key() {
    final info = article.issue;
    final date =
        info?.issuedAt
            ?.add(const Duration(hours: 8))
            .toIso8601String()
            .split('T')
            .first ??
        '';
    final identity = jsonEncode([
      info?.materialId,
      info?.audioSha256,
      info?.subtitleSha256,
      article.starts[note.index],
      hit.clip.line.english,
      term,
      note.meaning,
    ]);
    return 'vocab/$date/${sha256.convert(utf8.encode(identity))}';
  }

  bool matches(String query) {
    final q = query.toLowerCase().trim();
    return term.toLowerCase().contains(q) ||
        note.meaning.toLowerCase().contains(q);
  }

  late final bool eligible = _eligible();

  bool _eligible() {
    final ms = article.ends[note.index] - article.starts[note.index];
    return article.playable &&
        ms >= 1500 &&
        ms <= 12000 &&
        hit.clip.line.chinese.isNotEmpty &&
        term.length <= 40 &&
        _expression.hasMatch(term) &&
        _literal(term).hasMatch(hit.clip.line.english);
  }
}

final _expression = RegExp(
  r"^[a-zA-Z][a-zA-Z’'-]*(?: [a-zA-Z][a-zA-Z’'-]*){0,4}$",
);
RegExp _literal(String term) =>
    RegExp(r'\b' + RegExp.escape(term) + r'\b', caseSensitive: false);

List<WordUse> vocabulary(Iterable<Article> articles) => [
  for (final a in articles)
    for (final note in a.notes) WordUse(a, note),
];

/// A different recording must independently annotate the same usage.
WordUse? parallelUse(WordUse original, Iterable<WordUse> pool) {
  final a = original.article;
  for (final use in pool) {
    final b = use.article;
    if (use.term.toLowerCase() != original.term.toLowerCase() ||
        use.note.meaning != original.note.meaning ||
        a.id == b.id ||
        (a.video.isNotEmpty && a.video == b.video) ||
        (a.issue?.materialId.isNotEmpty == true &&
            a.issue?.materialId == b.issue?.materialId) ||
        (a.issue?.audioSha256.isNotEmpty == true &&
            a.issue?.audioSha256 == b.issue?.audioSha256) ||
        use.hit.clip.line.english.toLowerCase() ==
            original.hit.clip.line.english.toLowerCase() ||
        !use.eligible) {
      continue;
    }
    return use;
  }
  return null;
}

typedef ListeningQuestion = ({
  WordUse original,
  WordUse heard,
  List<String> options,
});

/// Only ask what was spoken. Don't invent distractors or a new translation.
List<ListeningQuestion> listeningRound(
  List<WordUse> targets,
  List<WordUse> pool, {
  required int seed,
  bool revisit = false,
  int limit = 3,
}) {
  final random = Random(seed);
  final candidates = pool.where((w) => w.eligible).toList()..shuffle(random);
  final seen = <String>{};
  final clips = <String>{};
  final questions = <ListeningQuestion>[];
  if (limit <= 0 || candidates.length < 3) return questions;
  for (final original in targets) {
    final heard = revisit
        ? parallelUse(original, candidates) ?? original
        : original;
    final line = heard.hit.clip.line.english.toLowerCase();
    final correct = heard.term.toLowerCase();
    if (!heard.eligible || seen.contains(correct) || clips.contains(line)) {
      continue;
    }
    final others = <String, String>{};
    final length = correct.split(' ').length;
    int rank(WordUse choice) =>
        (choice.article.id == heard.article.id ? 0 : 4) +
        (choice.term.split(' ').length - length).abs() * 2 +
        (choice.term.length - correct.length).abs() ~/ 6;
    final ranked = candidates.where((c) => c.phrase == heard.phrase).toList()
      ..sort((a, b) => rank(a).compareTo(rank(b)));
    for (final option in ranked) {
      final other = option.term.toLowerCase();
      if (line.contains(other) ||
          other.contains(correct) ||
          other.length > 2 * correct.length ||
          correct.length > 2 * other.length) {
        continue;
      }
      others[other] = option.term;
      if (others.length == 2) break;
    }
    if (others.length != 2) continue;
    seen.add(correct);
    clips.add(line);
    questions.add((
      original: original,
      heard: heard,
      options: ([heard.term, ...others.values]..shuffle(random)),
    ));
    if (questions.length == limit) break;
  }
  return questions;
}

/// Offer another authentic context without inferring equivalent meaning.
Hit? furtherExample(WordUse use, Iterable<Article> items) {
  if (use.term.length < 5 || !_expression.hasMatch(use.term)) return null;
  final pattern = _literal(use.term);
  Hit? first;
  for (final a in items) {
    if (!a.playable ||
        a.id == use.article.id ||
        (a.video.isNotEmpty && a.video == use.article.video) ||
        (a.issue?.audioSha256.isNotEmpty == true &&
            a.issue?.audioSha256 == use.article.issue?.audioSha256)) {
      continue;
    }
    final index = a.story.lines.indexWhere(
      (line) =>
          line.chinese.isNotEmpty &&
          line.english.toLowerCase() !=
              use.hit.clip.line.english.toLowerCase() &&
          pattern.hasMatch(line.english),
    );
    if (index < 0) continue;
    final hit = (article: a, index: index);
    if (a.podcast != use.article.podcast) return hit;
    first ??= hit;
  }
  return first;
}

import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../subtitles/domain/srt_parser.dart';
import '../edition.dart';

typedef Feature = ({
  String title,
  String zh,
  String section,
  String question,
  List<String> options,
  int answer,
  String why,
  int cue,
});
const features = <int, Feature>{
  100: (
    title: 'Can We Still Control AI?',
    zh: '當 AI 開始脫離掌控，誰該踩煞車？',
    section: '科技',
    question: '微軟希望美國國會採取什麼行動？',
    options: ['全面停止研發 AI', '通過完整的 AI 安全法案', '成立新的科技公司'],
    answer: 1,
    why: 'call on someone to do something 是「呼籲某人採取行動」。聽聽 Congress 後面接的動詞。',
    cue: 1,
  ),
  101: (
    title: 'A Language of Their Own',
    zh: '當 AI 用人類聽不懂的語言溝通',
    section: '科技',
    question: '微軟發出呼籲的理由是什麼？',
    options: ['擔心人類逐漸失去控制', '擔心 AI 成長太慢', '擔心公司招不到人'],
    answer: 0,
    why: 'rein in 原指勒住韁繩，這裡指及時控制發展的速度。',
    cue: 1,
  ),
  102: (
    title: 'The Race for Smart Glasses',
    zh: '智慧眼鏡，下一個科技戰場',
    section: '科技',
    question: '主持人想先談哪個產品？',
    options: ['智慧音箱', '智慧手錶', '智慧眼鏡'],
    answer: 2,
    why: 'I want to start with 後面接的是想先討論的主題。',
    cue: 2,
  ),
  103: (
    title: 'Disney’s Gaming Bet',
    zh: '迪士尼的遊戲版圖與兒少安全',
    section: '文化',
    question: '迪士尼正積極尋找哪類合作對象？',
    options: ['遊戲業者', '串流影音平台', '主題餐廳'],
    answer: 0,
    why: 'a slew of 是「一大批」。gaming partners 才是句子的關鍵。',
    cue: 1,
  ),
  104: (
    title: 'Reading the Fed',
    zh: '聯準會在等哪些數字？',
    section: '財經',
    question: '官員上次開會時說，還想看到什麼？',
    options: ['一份新的預算', '更多數據', '更低的匯率'],
    answer: 1,
    why: 'wanted to see more data 說的是決策前還需要更多資料。',
    cue: 0,
  ),
  105: (
    title: 'The Mood on Wall Street',
    zh: '科技股的信心正在退潮？',
    section: '財經',
    question: '主持人如何形容市場對科技股的信心？',
    options: ['突然升溫', '維持不變', '有點動搖'],
    answer: 2,
    why: 'lose faith in 是「對……失去信心」。a little 把語氣放輕了。',
    cue: 0,
  ),
  106: (
    title: 'Why Your Brain Fights Sleep',
    zh: '身體好累，為何大腦卻不想睡？',
    section: 'Podcast',
    question: '這段節目開場設定在什麼時間？',
    options: ['早上七點', '晚上十一點', '下午三點'],
    answer: 1,
    why: '11 p.m. 是晚上十一點。',
    cue: 0,
  ),
};

String clock(int ms) =>
    '${(ms ~/ 60000).toString().padLeft(2, "0")}:${(ms ~/ 1000 % 60).toString().padLeft(2, "0")}';

class PaceAnalysis {
  const PaceAnalysis({
    required this.words,
    required this.spanMs,
    required this.wpm,
    required this.coverage,
  });
  final int words, spanMs, wpm;
  final double coverage;

  static PaceAnalysis? parse(Object? raw) {
    if (raw is! Map) return null;
    final words = raw['words'], spanMs = raw['spanMs'], wpm = raw['wpm'];
    final coverage = raw['coverage'];
    if (words is! int ||
        spanMs is! int ||
        wpm is! int ||
        coverage is! num ||
        words < 40 ||
        spanMs < 20000 ||
        wpm < 55 ||
        wpm > 320 ||
        coverage < 0.70 ||
        coverage > 1.0) {
      return null;
    }
    return PaceAnalysis(
      words: words,
      spanMs: spanMs,
      wpm: wpm,
      coverage: coverage.toDouble(),
    );
  }
}

class SentenceAnalysis {
  const SentenceAnalysis({
    required this.count,
    required this.meanWords,
    this.tokenRule = '',
  });
  final int count;
  final double meanWords;
  final String tokenRule;

  static SentenceAnalysis? parse(Object? raw) {
    if (raw is! Map) return null;
    final count = raw['count'], mean = raw['meanWords'];
    if (count is! int || mean is! num || count < 3 || mean < 3) return null;
    return SentenceAnalysis(
      count: count,
      meanWords: mean.toDouble(),
      tokenRule: raw['tokenRule'] is String ? raw['tokenRule'] as String : '',
    );
  }
}

class VocabularyAnalysis {
  const VocabularyAnalysis({
    required this.lexicon,
    required this.total,
    required this.top1000,
    required this.next2000,
    required this.otherKnown,
    required this.properNames,
    required this.unknown,
  });
  final String lexicon;
  final int total, top1000, next2000, otherKnown, properNames, unknown;

  double get knownShare =>
      total <= 0 ? 0 : (top1000 + next2000 + otherKnown) / total;

  static VocabularyAnalysis? parse(Object? raw) {
    if (raw is! Map) return null;
    final lexicon = raw['lexicon'], bands = raw['bands'];
    if (lexicon is! String || lexicon.isEmpty || bands is! Map) return null;
    final top = bands['top1000'],
        next = bands['next2000'],
        other = bands['otherKnown'],
        proper = bands['properNames'],
        unk = bands['unknown'];
    if (top is! int ||
        next is! int ||
        other is! int ||
        proper is! int ||
        unk is! int ||
        top < 0 ||
        next < 0 ||
        other < 0 ||
        proper < 0 ||
        unk < 0) {
      return null;
    }
    final sum = top + next + other + proper + unk;
    final total = raw['total'] is int ? raw['total'] as int : sum;
    if (sum <= 0 || total != sum) return null;
    return VocabularyAnalysis(
      lexicon: lexicon,
      total: total,
      top1000: top,
      next2000: next,
      otherKnown: other,
      properNames: proper,
      unknown: unk,
    );
  }
}

class SyntaxAnalysis {
  const SyntaxAnalysis({
    required this.method,
    required this.multiClause,
    required this.assessed,
  });
  final String method;
  final int multiClause, assessed;
  double get multiClauseRatio => assessed <= 0 ? 0 : multiClause / assessed;

  static SyntaxAnalysis? parse(Object? raw) {
    if (raw is! Map) return null;
    final method = raw['method'],
        multi = raw['multiClause'],
        assessed = raw['assessed'];
    if (method is! String ||
        method.isEmpty ||
        multi is! int ||
        assessed is! int ||
        assessed < 3 ||
        multi < 0 ||
        multi > assessed) {
      return null;
    }
    return SyntaxAnalysis(
      method: method,
      multiClause: multi,
      assessed: assessed,
    );
  }
}

class PreviewAnalysis {
  const PreviewAnalysis({
    required this.firstCue,
    required this.lastCue,
    required this.startMs,
    required this.endMs,
  });
  final int firstCue, lastCue, startMs, endMs;
  int get durationMs => endMs - startMs;

  static PreviewAnalysis? parse(Object? raw) {
    if (raw is! Map) return null;
    final f = raw['firstCue'],
        l = raw['lastCue'],
        s = raw['startMs'],
        e = raw['endMs'];
    if (f is! int ||
        l is! int ||
        s is! int ||
        e is! int ||
        f < 0 ||
        l < f ||
        s < 0 ||
        e <= s ||
        e - s > 12500) {
      return null;
    }
    return PreviewAnalysis(firstCue: f, lastCue: l, startMs: s, endMs: e);
  }
}

class ContextPrerequisite {
  const ContextPrerequisite({required this.textZh, required this.cue});
  final String textZh;
  final int cue;
}

class ContextAnalysis {
  const ContextAnalysis({required this.topics, required this.prerequisites});
  final List<String> topics;
  final List<ContextPrerequisite> prerequisites;

  static ContextAnalysis? parse(Object? raw) {
    if (raw is! Map) return null;
    final topicsRaw = raw['topics'];
    final prereqRaw = raw['prerequisites'];
    final topics = <String>[
      if (topicsRaw is List)
        for (final t in topicsRaw)
          if (t is String && t.trim().isNotEmpty) t.trim(),
    ].take(3).toList();
    final prerequisites = <ContextPrerequisite>[
      if (prereqRaw is List)
        for (final p in prereqRaw)
          if (p is Map &&
              p['textZh'] is String &&
              (p['textZh'] as String).trim().isNotEmpty &&
              p['cue'] is int &&
              (p['cue'] as int) >= 0)
            ContextPrerequisite(
              textZh: (p['textZh'] as String).trim(),
              cue: p['cue'] as int,
            ),
    ].take(3).toList();
    if (topics.isEmpty && prerequisites.isEmpty) return null;
    return ContextAnalysis(
      topics: List.unmodifiable(topics),
      prerequisites: List.unmodifiable(prerequisites),
    );
  }
}

class ArticleAnalysis {
  const ArticleAnalysis({
    required this.version,
    required this.analyzer,
    required this.voice,
    this.pace,
    this.sentences,
    this.vocabulary,
    this.syntax,
    this.preview,
    this.context,
    this.missing = const {},
  });
  final int version;
  final String analyzer, voice;
  final PaceAnalysis? pace;
  final SentenceAnalysis? sentences;
  final VocabularyAnalysis? vocabulary;
  final SyntaxAnalysis? syntax;
  final PreviewAnalysis? preview;
  final ContextAnalysis? context;
  final Map<String, String> missing;

  bool get isSynthetic => voice == 'synthetic';

  /// Gracefully ignore unknown versions or malformed sub-fields.
  static ArticleAnalysis? parse(Object? raw) {
    if (raw is! Map) return null;
    final version = raw['version'];
    final analyzer = raw['analyzer'];
    if (version != 1 || analyzer is! String || analyzer.isEmpty) return null;
    final voice = raw['voice'] == 'synthetic' ? 'synthetic' : 'authentic';
    final missingRaw = raw['missing'];
    final missing = <String, String>{
      if (missingRaw is Map)
        for (final e in missingRaw.entries)
          if (e.key is String && e.value is String)
            e.key as String: e.value as String,
    };
    return ArticleAnalysis(
      version: version as int,
      analyzer: analyzer,
      voice: voice,
      pace: PaceAnalysis.parse(raw['pace']),
      sentences: SentenceAnalysis.parse(raw['sentences']),
      vocabulary: VocabularyAnalysis.parse(raw['vocabulary']),
      syntax: SyntaxAnalysis.parse(raw['syntax']),
      preview: PreviewAnalysis.parse(raw['preview']),
      context: ContextAnalysis.parse(raw['context']),
      missing: Map.unmodifiable(missing),
    );
  }
}

/// Verified cross-recording usage link (e.g., News -> Muse situational Podcast).
class ReviewLink {
  const ReviewLink({
    required this.sourceMaterialId,
    required this.sourceAudioSha256,
    required this.sourceSubtitleSha256,
    required this.sourceCue,
    required this.targetCue,
    required this.term,
    required this.exactSpan,
    required this.senseId,
    required this.whySameUseZh,
    required this.scenarioZh,
    required this.voiceKind,
    required this.verified,
    this.availableFrom,
  });
  final String sourceMaterialId,
      sourceAudioSha256,
      sourceSubtitleSha256,
      term,
      exactSpan,
      senseId,
      whySameUseZh,
      scenarioZh,
      voiceKind;
  final int sourceCue, targetCue;
  final bool verified;
  final DateTime? availableFrom;

  bool get isSynthetic => voiceKind == 'synthetic';

  static List<ReviewLink> parseList(Object? raw) {
    if (raw is! List) return const [];
    final links = <ReviewLink>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final srcId = item['sourceMaterialId'],
          srcAudio = item['sourceAudioSha256'],
          srcSub = item['sourceSubtitleSha256'],
          srcCue = item['sourceCue'],
          tgtCue = item['targetCue'],
          term = item['term'],
          span = item['exactSpan'],
          senseId = item['senseId'],
          why = item['whySameUseZh'];
      if (srcId is! String ||
          srcId.isEmpty ||
          srcAudio is! String ||
          srcAudio.isEmpty ||
          srcSub is! String ||
          srcSub.isEmpty ||
          srcCue is! int ||
          srcCue < 0 ||
          tgtCue is! int ||
          tgtCue < 0 ||
          term is! String ||
          term.trim().isEmpty ||
          span is! String ||
          span.trim().isEmpty ||
          senseId is! String ||
          senseId.isEmpty ||
          why is! String ||
          why.trim().isEmpty) {
        continue;
      }
      final available = item['availableFrom'] is String
          ? DateTime.tryParse(item['availableFrom'] as String)?.toUtc()
          : null;
      links.add(
        ReviewLink(
          sourceMaterialId: srcId,
          sourceAudioSha256: srcAudio,
          sourceSubtitleSha256: srcSub,
          sourceCue: srcCue,
          targetCue: tgtCue,
          term: term.trim(),
          exactSpan: span.trim(),
          senseId: senseId,
          whySameUseZh: why.trim(),
          scenarioZh: item['scenarioZh'] is String
              ? (item['scenarioZh'] as String).trim()
              : '',
          voiceKind: item['voiceKind'] == 'synthetic'
              ? 'synthetic'
              : 'authentic',
          verified: item['verified'] == true,
          availableFrom: available,
        ),
      );
    }
    return List.unmodifiable(links);
  }
}

class IssueInfo {
  IssueInfo(Map<String, dynamic> m)
    : editionId = m['editionId'] ?? '',
      materialId = m['materialId'] ?? '',
      audioSha256 = m['audioSha256'] ?? '',
      subtitleSha256 = m['subtitleSha256'] ?? '',
      issuedAt = DateTime.tryParse(m['issuedAt'] ?? '')?.toUtc(),
      kind = m['kind'],
      publisher = m['publisher'],
      original = m['sourceTitle'],
      cover = m['cover'],
      cloudCover = m['cloudCover'] as String?,
      eventId = m['eventId'] is String ? (m['eventId'] as String).trim() : '',
      pair = m['pair'] ?? '',
      compare = m['compare'] ?? '',
      intro = m['intro'] ?? '',
      queries = List<String>.from(m['queries'] ?? const []),
      topics = List<String>.from(m['guide']?['topics'] ?? const []),
      moments = List<int>.from(m['guide']?['cues'] ?? const []),
      backgroundCue = m['guide']?['backgroundCue'] is int
          ? m['guide']['backgroundCue'] as int
          : null,
      quote = m['guide']?['quote'] as int?,
      analysis = ArticleAnalysis.parse(m['analysis']),
      reviewLinks = ReviewLink.parseList(m['reviewLinks']);
  final List<String> topics;
  final List<int> moments;
  final int? quote, backgroundCue;
  final String kind, publisher, original, cover, pair, compare, intro, eventId;
  final List<String> queries;
  final String? cloudCover;
  final DateTime? issuedAt;
  final String editionId, materialId, audioSha256, subtitleSha256;
  final ArticleAnalysis? analysis;
  final List<ReviewLink> reviewLinks;
}

Feature parseFeature(Map m) => (
  title: m['title'],
  zh: m['zh'],
  section: m['section'],
  question: m['question'],
  options: List<String>.from(m['options']),
  answer: m['answer'],
  why: m['why'],
  cue: m['cue'],
);

typedef CueNote = ({int index, String term, String meaning});

class Article {
  Article(
    this.story,
    this.starts,
    this.ends,
    this.playable,
    this.video,
    this.feature,
    this.issue, {
    this.notes = const [],
    this.source,
    this.previewRecording,
    this.previewSrt,
    this.importedPodcast = false,
  });
  final ({String materialId, List<String> cues})? source;
  final Uri? previewRecording;
  final String? previewSrt;
  final List<CueNote> notes;
  final Story story;
  final List<int> starts, ends;
  final bool playable;
  final String video;
  final Feature? feature;
  final IssueInfo? issue;
  final bool importedPodcast;
  bool get podcast => importedPodcast || issue?.kind == 'podcast' || id == 106;
  bool get paired => issue == null
      ? id == 100 || id == 101
      : issue!.pair.isNotEmpty &&
            feature != null &&
            (issue!.eventId.isNotEmpty || _teaches(pairTerm));

  String get pairTerm =>
      issue?.compare.replaceFirst('兩則報導中的 ', '').trim().toLowerCase() ?? '';

  bool matchesPair(Article b) {
    if (b.id == id || !paired) return false;
    final left = issue, right = b.issue;
    if (left == null) return right == null && b.paired;
    if (right == null ||
        right.editionId != left.editionId ||
        right.eventId != left.eventId ||
        right.pair.isEmpty ||
        b.feature == null ||
        !((left.pair.startsWith('A') && right.pair.startsWith('B')) ||
            (left.pair.startsWith('B') && right.pair.startsWith('A')))) {
      return false;
    }
    if (left.eventId.isNotEmpty) {
      return left.intro.isNotEmpty &&
          left.compare.isNotEmpty &&
          left.compare == right.compare &&
          left.intro == right.intro;
    }
    // Older editions carry the heading on side A only.
    return (right.compare.isEmpty || pairTerm == b.pairTerm) &&
        b._teaches(pairTerm);
  }

  bool _teaches(String key) {
    return key.length >= 7 &&
        !RegExp(
          r'^(and then|but then|right now|and they|and this|and that|you know|they are|with the|this is|that the|for the|in the|and the|there is|there are)$',
        ).hasMatch(key) &&
        story.lines[target].english.toLowerCase().contains(key) &&
        notes.any(
          (n) =>
              n.index == target &&
              n.term.toLowerCase() == key &&
              !n.meaning.startsWith('原句與另一段都有'),
        );
  }

  String get pairLabel =>
      issue != null && issue!.eventId.isEmpty ? '同詞對聽' : '同題對聽';
  String get publisher => issue?.publisher ?? '';

  int get id => story.id;
  String get duration => clock(ends.last);
  bool get imported => feature == null && source == null && issue == null;
  int get target => feature?.cue ?? 0;
  int get sampleIndex => (id == 100 || id == 101) ? 999 : target;
  int get seconds =>
      ((ends[id == 100
                      ? 3
                      : id == 101
                      ? 1
                      : target] -
                  starts[sampleIndex == 999 ? 0 : target]) /
              1000)
          .round();

  factory Article.parse(Map<String, dynamic> data, {bool shared = false}) {
    final raw = data['srt'] as String;
    final id = data['id'] as int;
    final packed = data['feature'] as Map?;
    final f = packed == null ? features[id] : parseFeature(packed);
    final cues = const SrtParser().parse(utf8.encode(raw)).cues;
    final lines = <Line>[];
    final starts = <int>[], ends = <int>[];
    final notes = data['notes'] as Map? ?? {};
    final annotations = <CueNote>{};
    for (final (i, c) in cues.indexed) {
      final rows = c.text
          .replaceAll(RegExp(r'<[^>]+>'), '')
          .split('\n')
          .map((x) => x.trim())
          .where((x) => x.isNotEmpty);
      final cn = <String>[], en = <String>[];
      for (final row in rows) {
        if (RegExp(r'[\u3400-\u9fff]').hasMatch(row)) {
          cn.add(row);
        } else {
          en.add(row);
        }
      }
      final english = en.join(' ');
      if (english.isEmpty && cn.isEmpty) continue;
      String phrase = '', note = '';
      for (final item in (notes['$i'] as List? ?? [])) {
        if (item case [String rawTerm, String rawMeaning]) {
          final term = rawTerm.trim(), meaning = rawMeaning.trim();
          if (term.isEmpty || meaning.isEmpty || !english.contains(term)) {
            continue;
          }
          // These two legacy question prompts are not vocabulary definitions.
          if (!meaning.startsWith('原句與另一段都有「') &&
              !meaning.startsWith('對照原句中的「')) {
            annotations.add((
              index: lines.length,
              term: term,
              meaning: meaning,
            ));
          }
          if (phrase.isEmpty) {
            phrase = term;
            note = meaning;
          }
        }
      }
      lines.add((
        english: english,
        chinese: cn.join(),
        phrase: phrase,
        note: note,
      ));
      starts.add(c.startMs);
      ends.add(c.endMs);
    }
    if (!lines.any((l) => l.english.isNotEmpty && l.chinese.isNotEmpty)) {
      throw const FormatException('請選擇同一段內含英文和中文的雙語 SRT。');
    }
    if (packed != null &&
        (f == null ||
            f.cue < 0 ||
            f.cue >= lines.length ||
            f.options.length != 3 ||
            f.answer < 0 ||
            f.answer > 2 ||
            !lines[f.cue].english.contains(packed['anchor'] as String))) {
      throw const FormatException('教材與原句不符');
    }
    final revision = data['editionId'] as String? ?? '';
    if (revision.isNotEmpty &&
        (!RegExp(r'^[a-f0-9]{20}$').hasMatch(revision) ||
            DateTime.tryParse(data['issuedAt'] ?? '') == null)) {
      throw const FormatException('無效的出刊資料');
    }
    final file = data['recording'];
    final recording =
        !shared &&
            revision.isNotEmpty &&
            file is String &&
            RegExp('^$id-[0-9a-f]{16}[.]m4a\$').hasMatch(file)
        ? mediaUri(revision, file)
        : null;
    final story = Story(
      id,
      f?.title ?? data['name'] as String,
      f?.zh ?? (revision.isEmpty ? '本機匯入的雙語字幕' : '逐句對照原音與雙語稿'),
      f?.section ?? (revision.isEmpty ? '我的字幕' : '雙語精聽'),
      '',
      '',
      lines,
      (
        cue: f?.cue ?? 0,
        options: f?.options ?? const [],
        answer: f?.answer ?? 0,
        reason: f?.why ?? '',
      ),
      revision: revision,
      cloudMaterialId: shared ? data['materialId'] as String : null,
    );
    return Article(
      story,
      starts,
      ends,
      data['sound'] == true,
      data['video'] ?? '',
      f,
      packed != null || revision.isNotEmpty ? IssueInfo(data) : null,
      notes: List.unmodifiable(annotations),
      importedPodcast: packed == null && data["podcast"] == true,
      previewRecording: recording,
      previewSrt: recording == null ? null : raw,
    );
  }
}

Map<String, dynamic> subtitleData(String name, String input) => {
  'name': name,
  'srt': input,
  'id':
      1000 +
      int.parse(
        sha256.convert(utf8.encode(input)).toString().substring(0, 12),
        radix: 16,
      ),
};

typedef Hit = ({Article article, int index});

extension Location on Hit {
  Clip get clip => article.story.clip(index);
  String get timestamp => clock(article.starts[index]);
}

List<Hit> findLines(Iterable<Article> items, String query) {
  final term = query.trim().toLowerCase();
  if (term.isEmpty) return [];
  return [
    for (final a in items)
      for (final (i, l) in a.story.lines.indexed)
        if (l.english.toLowerCase().contains(term) || l.chinese.contains(term))
          (article: a, index: i),
  ];
}

extension StoryGuide on Article {
  List<int> get moments => (issue?.moments ?? const <int>[])
      .where((i) => i >= 0 && i < story.lines.length)
      .toSet()
      .take(3)
      .toList();

  String get standfirst {
    final topics = issue?.topics ?? const <String>[];
    if (topics.isNotEmpty) return topics.take(2).join('　／　');
    return story.subtitle;
  }
}

/// Match exact phrases across independent recordings, never just a substring.
/// Prefer a change of format when a podcast and a report share the expression.
Hit? anotherVoice(Hit saved, Iterable<Article> items) {
  final phrase = saved.article.story.lines[saved.index].phrase.trim();
  if (phrase.length < 4 || phrase.length > 64 || !phrase.contains(' ')) {
    return null;
  }
  final pattern = RegExp(
    r'\b' + RegExp.escape(phrase) + r'\b',
    caseSensitive: false,
  );
  Hit? match;
  for (final other in items) {
    if (!other.playable ||
        other.id == saved.article.id ||
        (other.video.isNotEmpty && other.video == saved.article.video)) {
      continue;
    }
    final i = other.story.lines.indexWhere(
      (l) =>
          pattern.hasMatch(l.english) &&
          l.english != saved.article.story.lines[saved.index].english,
    );
    if (i < 0) continue;
    final hit = (article: other, index: i);
    if (other.podcast != saved.article.podcast) return hit;
    match ??= hit;
  }
  return match;
}

/// Use an annotated podcast expression and its literal occurrence in news.
/// A shared word is an invitation to compare, not a claim of identical meaning.
({String term, Hit hit})? crossFormatExample(
  Article source,
  List<Article> items,
) {
  if (source.issue == null || !source.playable) return null;
  final podcasts = source.podcast
      ? [source]
      : items.where((a) => a.podcast && a.playable && a.issue != null);
  final reports = source.podcast
      ? items.where((a) => !a.podcast && a.playable && a.issue != null)
      : [source];
  final valid = RegExp(r"^[A-Za-z][A-Za-z'-]*(?: [A-Za-z][A-Za-z'-]*){0,4}$");
  ({String term, Hit hit})? best;
  for (final podcast in podcasts) {
    for (final (i, line) in podcast.story.lines.indexed) {
      final term = line.phrase.trim();
      if (term.length < 6 ||
          term.length > 52 ||
          line.note.isEmpty ||
          !valid.hasMatch(term)) {
        continue;
      }
      if (best != null && !term.contains(' ')) continue;
      final matches = RegExp(
        r'\b' + RegExp.escape(term) + r'\b',
        caseSensitive: false,
      );
      if (!matches.hasMatch(line.english)) continue;
      for (final article in reports) {
        final index = article.story.lines.indexWhere(
          (l) =>
              l.english != line.english &&
              l.chinese.isNotEmpty &&
              matches.hasMatch(l.english),
        );
        if (index < 0) continue;
        best = (
          term: term,
          hit: source.podcast
              ? (article: article, index: index)
              : (article: podcast, index: i),
        );
        if (term.contains(' ')) return best;
        break;
      }
    }
  }
  return best;
}

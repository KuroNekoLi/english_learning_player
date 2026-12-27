import '../../library/domain/cloud_material_criteria.dart';
import '../../library/domain/material_repository.dart';
import 'news_catalog.dart';

/// An index entry alone is enough to browse and open the normal streaming player.
/// An editorial release adds original clips and challenges to this same entry.
class DailyEntry {
  const DailyEntry(this.published, {this.material, this.article});
  final DateTime? published;
  final LearningMaterial? material;
  final Article? article;
  DateTime? get day => published == null ? null : taipeiCalendarDay(published!);
  String get title => article?.story.title ?? material!.title;
  String get publisher =>
      article?.issue?.publisher ??
      material?.sourceChannelName ??
      knownNewsChannels[material?.sourceChannelId] ??
      'ELP';
  String get duration {
    final ms = material?.durationMs;
    return article?.duration ?? (ms == null || ms <= 0 ? '' : clock(ms));
  }

  bool get hasChallenge => article?.feature != null;
  bool get podcast =>
      article?.podcast == true ||
      RegExp(r'\bpodcasts?\b|播客|原創節目', caseSensitive: false).hasMatch(
        '${material?.sourceChannelName ?? ''} ${material?.title ?? ''}',
      );
}

bool publicMaterial(LearningMaterial m, String owner) =>
    m.ownerId == owner && m.status == MaterialStatus.cloudReady && m.isPlatform;

List<DailyEntry> dailyCatalog(
  List<Article> articles,
  List<LearningMaterial> materials,
  String owner,
) {
  final catalog = {
    for (final m in materials)
      if (publicMaterial(m, owner)) m.id: m,
  };
  final transcript = {
    for (final a in articles)
      if (a.source != null) a.source!.materialId: a,
  };
  final rows = <DailyEntry>[];
  final identities = <String>{};
  for (final a in articles) {
    final info = a.issue;
    if (info == null) continue;
    final id = info.materialId;
    final m = catalog[id];
    if (m != null &&
        info.audioSha256.isNotEmpty &&
        m.audioSha256 != null &&
        info.audioSha256 != m.audioSha256) {
      continue;
    }
    if (!identities.add(id.isEmpty ? 'article:${a.id}' : id)) continue;
    if (m != null) catalog.remove(id);
    rows.add(
      DailyEntry(info.issuedAt ?? m?.publishedAt, material: m, article: a),
    );
  }
  for (final m in catalog.values) {
    rows.add(DailyEntry(m.publishedAt, material: m, article: transcript[m.id]));
  }
  final order = {for (final (i, row) in rows.indexed) row: i};
  rows.sort((a, b) {
    final d = (b.published?.millisecondsSinceEpoch ?? -1).compareTo(
      a.published?.millisecondsSinceEpoch ?? -1,
    );
    return d != 0 ? d : order[a]!.compareTo(order[b]!);
  });
  return rows;
}

String issueDate(DateTime d) => '${d.year} 年 ${d.month} 月 ${d.day} 日';

class IssueSelection {
  IssueSelection(List<DailyEntry> all, DateTime? selected) {
    final news = all.where((e) => !e.podcast).toList();
    days = news.map((e) => e.day).whereType<DateTime>().toSet().toList();
    day = days.contains(selected) ? selected : days.firstOrNull;
    final edition = news.where((e) => e.day == day).toList();
    // Keep the first curated cover for the day. Late arrivals lead the live list.
    final leads = edition.reversed.where(
      (e) => e.hasChallenge && e.article!.issue!.compare.isNotEmpty,
    );
    lead =
        leads.firstOrNull ??
        edition.reversed.where((e) => e.hasChallenge).firstOrNull ??
        edition.firstOrNull;
    archive = selected != null && days.contains(selected);
    remaining = (archive ? edition : news).where((e) => e != lead).toList();
    practice = edition.map((e) => e.article).whereType<Article>().toList();
  }
  late final List<DateTime> days;
  late final DateTime? day;
  late final bool archive;
  late final DailyEntry? lead;
  late final List<DailyEntry> remaining;
  late final List<Article> practice;
}

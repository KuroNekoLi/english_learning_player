import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/account/account_scope_providers.dart';
import '../../library/library_dependencies.dart';
import '../../library/library_view_model.dart';
import '../../library/domain/material_repository.dart';
import '../../subtitles/domain/subtitle_aligner.dart';
import '../../subtitles/domain/subtitle_models.dart';
import '../../subtitles/domain/subtitle_time.dart';
import '../domain/edition.dart';
import 'edition_view_model.dart';
import '../domain/news_catalog.dart';

/// Bounded local reads only. Never fetch a remote subtitle to populate the home page.
final readingsProvider = FutureProvider<List<Article>>((ref) async {
  final scope = ref.watch(accountScopeProvider);
  if (ref.watch(localResetGateProvider)) return [];
  final saved = ref.watch(editionProvider.select((j) => j.saved));
  final materials = await ref.watch(libraryViewModelProvider.future);
  if (!ref.mounted) return [];
  final local = recentAudio(
    materials,
    scope.ownerId,
  ).where((item) => item.subtitleTracks.isNotEmpty);
  final pinned = saved
      .map((key) => RegExp(r'^story-(-\d+)').firstMatch(key)?.group(1))
      .whereType<String>()
      .toSet();
  final candidates = [
    ...local.take(6),
    if (pinned.isNotEmpty)
      ...local
          .skip(6)
          .where((item) => pinned.contains(_storyId(item.id).toString())),
  ];
  if (candidates.isEmpty) return [];
  final repository = await ref.watch(materialRepositoryProvider.future);
  final results = <Article>[];
  for (final item in candidates) {
    if (!ref.mounted) return [];
    try {
      final tracks = await repository.listSubtitleTracks(item.id);
      final article = readingFrom(item, tracks);
      if (article != null) results.add(article);
    } catch (_) {
      // A broken or removed local track must not hide other readings.
    }
  }
  return results;
}, retry: (_, _) => null);

List<LearningMaterial> recentAudio(
  List<LearningMaterial> materials,
  String owner,
) =>
    materials
        .where(
          (m) =>
              m.ownerId == owner &&
              m.hasOfflineAudio &&
              m.status != MaterialStatus.archived &&
              m.status != MaterialStatus.error &&
              m.status != MaterialStatus.importing,
        )
        .toList()
      ..sort(
        (a, b) => (b.downloadedAt ?? b.createdAt).compareTo(
          a.downloadedAt ?? a.createdAt,
        ),
      );

Article? readingFrom(LearningMaterial item, List<SubtitleTrack> tracks) {
  SubtitleTrack? selected(String lang) => tracks
      .where(
        (track) =>
            track.materialId == item.id &&
            track.ownerId == item.ownerId &&
            track.isSelected &&
            track.languageTag.toLowerCase().split('-').first == lang,
      )
      .firstOrNull;
  final en = selected('en'), zh = selected('zh');
  if (en == null || zh == null) return null;
  final matches = const SubtitleAligner().align(
    sourceCues: en.cues,
    targetCues: zh.cues,
    sourceOffsetMs: en.offsetMs,
    targetOffsetMs: zh.offsetMs,
  );
  final targets = {for (final cue in zh.cues) cue.id: cue.text};
  final lines = <Line>[];
  final starts = <int>[], ends = <int>[];
  final cues = <String>[];
  String clean(String text) => text.replaceAll(RegExp(r'<[^>]+>'), '').trim();
  for (final (i, cue) in en.cues.indexed) {
    final english = clean(cue.text);
    final chinese = clean(
      matches[i].targetCueIds.map((id) => targets[id] ?? '').join(),
    );
    final end = subtitleToAudioMs(cue.endMs, en.offsetMs);
    if (end <= 0 || english.isEmpty || chinese.isEmpty) continue;
    // The word is a literal highlight, never a generated gloss or a fabricated quiz.
    final anchors =
        RegExp(r'\b[a-z]{6,}\b').allMatches(english).map((m) => m[0]!).toList()
          ..sort((a, b) => b.length.compareTo(a.length));
    lines.add((
      english: english,
      chinese: chinese,
      phrase: anchors.firstOrNull ?? '',
      note: '',
    ));
    starts.add(subtitleToAudioMs(cue.startMs, en.offsetMs).clamp(0, end));
    ends.add(end);
    cues.add(cue.id);
  }
  if (lines.isEmpty) return null;
  final id = _storyId(item.id);
  final story = Story(
    id,
    item.title,
    item.sourceChannelName ?? '我的教材庫',
    '雙語精聽',
    '',
    '',
    lines,
    (cue: 0, options: const [], answer: 0, reason: ''),
    cueKeys: [
      for (final (i, cue) in cues.indexed)
        _digest(jsonEncode([en.id, cue, lines[i].english])),
    ],
  );
  return Article(
    story,
    starts,
    ends,
    false,
    '',
    null,
    null,
    source: (materialId: item.id, cues: cues),
  );
}

String _digest(String value) =>
    sha256.convert(utf8.encode(value)).toString().substring(0, 12);
int _storyId(String id) => -1 - int.parse(_digest(id), radix: 16);

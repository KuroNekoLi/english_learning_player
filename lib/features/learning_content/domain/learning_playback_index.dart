import 'dart:collection';

import '../../subtitles/domain/subtitle_models.dart';
import '../learning_content_repository.dart';
import 'learning_document.dart';
import 'learning_source.dart';

typedef LearningHighlight = ({
  int start,
  int end,
  String itemId,
  int occurrenceIndex,
  String label,
  LearningItemKind kind,
  int occurrenceLength,
});

/// Map raw cue offsets to the exact whitespace-normalized renderer text.
final class CueDisplayText {
  CueDisplayText(String raw) {
    final buffer = StringBuffer();
    for (final token in RegExp(r'\S+', unicode: true).allMatches(raw)) {
      if (buffer.length > 0) buffer.write(' ');
      final start = buffer.length;
      buffer.write(token.group(0));
      _tokens.add((
        rawStart: token.start,
        rawEnd: token.end,
        displayStart: start,
      ));
    }
    text = buffer.toString();
  }
  late final String text;
  final _tokens = <({int rawStart, int rawEnd, int displayStart})>[];
  ({int start, int end})? range(int start, int end) {
    int? a, b;
    for (final t in _tokens) {
      if (start >= t.rawStart && start < t.rawEnd) {
        a = t.displayStart + start - t.rawStart;
      }
      if (end > t.rawStart && end <= t.rawEnd) {
        b = t.displayStart + end - t.rawStart;
      }
    }
    if (a == null ||
        b == null ||
        a >= b ||
        !isTextBoundary(text, a) ||
        !isTextBoundary(text, b)) {
      return null;
    }
    return (start: a, end: b);
  }
}

/// One immutable index per validated source/selected track, never per playhead.
/// A cue row must also match the normalized displayed text.
final class LearningPlaybackIndex {
  LearningPlaybackIndex._(this.documentId, this._rows, this._items);
  final String documentId;
  final Map<
    String,
    ({
      String text,
      List<LearningHighlight> highlights,
      List<LearningHighlight> items,
    })
  >
  _rows;
  final Map<String, LearningJson> _items;

  static LearningPlaybackIndex? build(
    LearningContentSnapshot? snapshot,
    SubtitleTrack english,
    SubtitleTrack? chinese,
  ) {
    final doc = snapshot?.validated;
    if (!english.isSelected ||
        (chinese != null &&
            (!chinese.isSelected ||
                chinese.ownerId != english.ownerId ||
                chinese.materialId != english.materialId)) ||
        snapshot?.revision.materialId != english.materialId ||
        snapshot?.canLocate != true ||
        doc == null ||
        snapshot!.englishTrackId != english.id ||
        snapshot.englishTrackRevision != english.revision ||
        snapshot.englishOffsetMs != english.offsetMs) {
      return null;
    }
    String hash(String lang, List<SubtitleCue> cues) => learningHash([
      'cue-anchor-v1',
      lang,
      for (final cue in cues) [cue.text, cue.startMs, cue.endMs],
    ]);
    if (hash('en', english.cues) != doc.source.englishAnchorHash ||
        (chinese == null ? null : hash('zh', chinese.cues)) !=
            doc.source.chineseAnchorHash ||
        english.cues.length != doc.source.cues.length) {
      return null;
    }
    for (var i = 0; i < english.cues.length; i++) {
      if (english.cues[i].id != doc.source.cues[i].id) return null;
    }
    final display = <int, CueDisplayText>{};
    final rows = <String, List<LearningHighlight>>{};
    final items = <String, LearningJson>{};
    final sentences = {
      for (final sentence in doc.source.sentences) sentence.id: sentence,
    };
    for (final item in doc.items) {
      final id = item['itemId'] as String;
      items[id] = item;
      final kind = LearningItemKind.values.byName(item['kind'] as String);
      final occurrences = (item['occurrences'] as List<Object?>)
          .cast<LearningJson>();
      for (final (index, occurrence) in occurrences.indexed) {
        final sentence = sentences[occurrence['sentenceId']]!;
        final spans = sentence.resolve(
          doc.source.cues,
          occurrence['start'] as int,
          occurrence['end'] as int,
        );
        for (final span in spans) {
          final cue = doc.source.cues[span.cueOrdinal];
          final normalized = display.putIfAbsent(
            span.cueOrdinal,
            () => CueDisplayText(cue.text),
          );
          final range = normalized.range(span.start, span.end);
          if (range == null) continue;
          rows.putIfAbsent(cue.id, () => []).add((
            start: range.start,
            end: range.end,
            itemId: id,
            occurrenceIndex: index,
            label: item['displayText'] as String,
            kind: kind,
            occurrenceLength:
                (occurrence['end'] as int) - (occurrence['start'] as int),
          ));
        }
      }
    }
    // Resolve overlaps into disjoint intervals. Expression > word; longer
    // occurrence > shorter; stable ID and occurrence order break ties.
    final resolved =
        <
          String,
          ({
            String text,
            List<LearningHighlight> highlights,
            List<LearningHighlight> items,
          })
        >{};
    for (final (ordinal, normalized) in display.entries.map(
      (e) => (e.key, e.value),
    )) {
      final id = doc.source.cues[ordinal].id;
      final allItems = rows[id];
      if (allItems == null || allItems.isEmpty) continue;
      // Grammar and sentence analysis are discoverable in the cue menu,
      // without underlining whole sentences or replacing lexical highlights.
      final candidates = allItems
          .where(
            (h) =>
                h.kind == LearningItemKind.vocabulary ||
                h.kind == LearningItemKind.expression,
          )
          .toList();
      final starts = <int, List<int>>{}, ends = <int, List<int>>{};
      for (final (index, h) in candidates.indexed) {
        starts.putIfAbsent(h.start, () => []).add(index);
        ends.putIfAbsent(h.end, () => []).add(index);
      }
      final points = {...starts.keys, ...ends.keys}.toList()..sort();
      final active = SplayTreeSet<int>((a, b) {
        final x = candidates[a], y = candidates[b];
        final priority =
            (y.kind == LearningItemKind.expression ? 1 : 0) -
            (x.kind == LearningItemKind.expression ? 1 : 0);
        if (priority != 0) return priority;
        final length = y.occurrenceLength.compareTo(x.occurrenceLength);
        if (length != 0) return length;
        final id = x.itemId.compareTo(y.itemId);
        if (id != 0) return id;
        final occurrence = x.occurrenceIndex.compareTo(y.occurrenceIndex);
        return occurrence != 0 ? occurrence : a.compareTo(b);
      });
      final result = <LearningHighlight>[];
      for (var i = 0; i + 1 < points.length; i++) {
        final a = points[i], b = points[i + 1];
        for (final index in ends[a] ?? const <int>[]) {
          active.remove(index);
        }
        active.addAll(starts[a] ?? const <int>[]);
        if (active.isEmpty) continue;
        final h = candidates[active.first];
        if (result.isNotEmpty &&
            result.last.end == a &&
            result.last.itemId == h.itemId &&
            result.last.occurrenceIndex == h.occurrenceIndex) {
          final prev = result.removeLast();
          result.add((
            start: prev.start,
            end: b,
            itemId: h.itemId,
            occurrenceIndex: h.occurrenceIndex,
            label: h.label,
            kind: h.kind,
            occurrenceLength: h.occurrenceLength,
          ));
        } else {
          result.add((
            start: a,
            end: b,
            itemId: h.itemId,
            occurrenceIndex: h.occurrenceIndex,
            label: h.label,
            kind: h.kind,
            occurrenceLength: h.occurrenceLength,
          ));
        }
      }
      resolved[id] = (
        text: normalized.text,
        highlights: List.unmodifiable(result),
        items: List.unmodifiable(
          {for (final h in allItems) (h.itemId, h.occurrenceIndex): h}.values,
        ),
      );
    }
    return LearningPlaybackIndex._(
      snapshot.revision.documentId,
      Map.unmodifiable(resolved),
      Map.unmodifiable(items),
    );
  }

  List<LearningHighlight> highlights(String cueId, String displayedText) {
    final row = _rows[cueId];
    return row?.text == displayedText ? row!.highlights : const [];
  }

  List<LearningHighlight> itemsForCue(String cueId, String displayedText) {
    final row = _rows[cueId];
    return row?.text == displayedText ? row!.items : const [];
  }

  LearningJson? item(String itemId) => _items[itemId];
}

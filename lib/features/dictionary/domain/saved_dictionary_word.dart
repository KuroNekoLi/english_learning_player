import 'word.dart';
import 'original_word_context.dart';

final class SavedDictionaryWord {
  SavedDictionaryWord({
    required this.word,
    List<OriginalWordContext> originalContexts = const [],
    OriginalWordContext? originalContext,
  }) : originalContexts = List.unmodifiable(
         _uniqueContexts([...originalContexts, ?originalContext])
           ..sort(_compareContexts),
       );

  final Word word;
  final List<OriginalWordContext> originalContexts;

  /// Compatibility accessor for older call sites and the legacy word payload.
  OriginalWordContext? get originalContext =>
      originalContexts.isEmpty ? null : originalContexts.first;

  String get key => word.word;
}

List<OriginalWordContext> _uniqueContexts(
  Iterable<OriginalWordContext> contexts,
) {
  final unique = <String, OriginalWordContext>{};
  for (final context in contexts) {
    unique.putIfAbsent(context.dedupeKey, () => context);
  }
  return unique.values.toList(growable: false);
}

int _compareContexts(OriginalWordContext a, OriginalWordContext b) {
  final byTitle = a.materialTitle.compareTo(b.materialTitle);
  if (byTitle != 0) return byTitle;
  final byStart = a.startMs.compareTo(b.startMs);
  if (byStart != 0) return byStart;
  final byMaterial = a.materialId.compareTo(b.materialId);
  return byMaterial != 0 ? byMaterial : a.english.compareTo(b.english);
}

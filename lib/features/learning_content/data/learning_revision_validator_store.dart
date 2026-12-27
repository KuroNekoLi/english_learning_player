import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/account/account_scope.dart';
import '../../library/data/sqlite_subtitle_track_store.dart';
import '../../subtitles/domain/subtitle_models.dart';
import '../../subtitles/domain/subtitle_timeline.dart';
import '../domain/learning_content_repository.dart';
import '../domain/learning_document.dart';
import '../domain/learning_document_codec.dart';
import '../domain/learning_source.dart';

/// Stateless transactional helper shared by learning-content and
/// personal-learning repositories so neither instantiates the other.
final class LearningRevisionValidatorStore {
  const LearningRevisionValidatorStore(
    this._scope,
    this._db, {
    LearningContentValidator? validator,
  }) : _validator = validator ?? const LearningContentValidator();

  final AccountScope _scope;
  final DatabaseConnectionUser _db;
  final LearningContentValidator _validator;

  String get _ownerId => _scope.ownerId;

  static const _revisionColumns = '''
    d.owner_id, d.material_id, d.document_id, d.generation_key, d.imported_at_ms,
    CASE WHEN c.document_id = d.document_id THEN 1 ELSE 0 END AS selected
  ''';
  static const _revisionJoin = '''
    FROM learning_documents d LEFT JOIN learning_current c
    ON c.owner_id = d.owner_id AND c.material_id = d.material_id
  ''';

  Future<LearningContentSnapshot?> current(String materialId) async {
    final row = await _db
        .customSelect(
          'SELECT $_revisionColumns, d.payload_json $_revisionJoin '
          'WHERE d.owner_id = ? AND d.material_id = ? '
          'AND c.document_id = d.document_id LIMIT 1',
          variables: [
            Variable.withString(_ownerId),
            Variable.withString(materialId),
          ],
        )
        .getSingleOrNull();
    if (row == null) return null;
    return snapshot(row);
  }

  Future<LearningContentSnapshot> snapshot(QueryRow row) async {
    final revision = LearningRevision(
      materialId: row.read<String>('material_id'),
      documentId: row.read<String>('document_id'),
      generationKey: row.read<String>('generation_key'),
      importedAtMs: row.read<int>('imported_at_ms'),
      isSelected: row.read<int>('selected') == 1,
    );
    final bytes = utf8.encode(row.read<String>('payload_json'));
    late final LearningJson payload;
    try {
      payload = _validator.decode(bytes);
      if (canonicalLearningDocumentId(payload) != revision.documentId) {
        throw const LearningValidationException(
          'payloadHashMismatch',
          'document',
        );
      }
    } on LearningValidationException {
      return LearningContentSnapshot(
        revision: revision,
        availability: LearningAvailability.invalid,
      );
    }
    LearningContentSnapshot unavailable(LearningAvailability state) =>
        LearningContentSnapshot(
          revision: revision,
          availability: state,
          payload: payload,
        );
    try {
      final binding = await this.binding(revision.materialId);
      if (binding == null) {
        return unavailable(LearningAvailability.missingSubtitle);
      }
      final freshness = _validator.freshness(payload, binding.source);
      if (freshness != LearningFreshness.current) {
        return unavailable(LearningAvailability.values.byName(freshness.name));
      }
      final validated = _validator.validate(bytes, binding.source);
      if (validated.generationKey != revision.generationKey) {
        return LearningContentSnapshot(
          revision: revision,
          availability: LearningAvailability.invalid,
        );
      }
      return LearningContentSnapshot(
        revision: revision,
        availability: LearningAvailability.current,
        payload: validated.json,
        validated: validated,
        englishOffsetMs: binding.english.offsetMs,
        englishTrackId: binding.english.id,
        englishTrackRevision: binding.english.revision,
        timeline: SubtitleTimeline(binding.english, binding.chinese),
      );
    } on FormatException {
      return unavailable(LearningAvailability.invalid);
    } on LearningValidationException {
      return unavailable(LearningAvailability.invalid);
    }
  }

  Future<
    ({LearningSource source, SubtitleTrack english, SubtitleTrack? chinese})?
  >
  binding(String materialId) async {
    final tracks = await SqliteSubtitleTrackStore(
      _scope,
      _db,
    ).listSubtitleTracks(materialId);
    SubtitleTrack? english, chinese;
    for (final track in tracks.where((t) => t.isSelected)) {
      final lang = track.languageTag.toLowerCase().split('-').first;
      if (lang == 'en') {
        if (english != null) {
          throw const FormatException('ambiguousEnglishTrack');
        }
        english = track;
      } else if (lang == 'zh') {
        if (chinese != null) {
          throw const FormatException('ambiguousChineseTrack');
        }
        chinese = track;
      }
    }
    if (english == null) return null;
    return (
      source: LearningSource.fromTracks(english, chinese: chinese),
      english: english,
      chinese: chinese,
    );
  }
}

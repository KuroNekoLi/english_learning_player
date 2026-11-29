import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/db/local_database.dart';
import '../domain/original_word_context.dart';

typedef WordContextProjection = ({
  String subtitleVersion,
  String inputKey,
  Map<String, List<OriginalWordContext>> contexts,
});

/// Stores only the current derived word examples, including empty results.
/// Playback subtitle bytes and append-only word history keep their own stores.
final class SqliteWordContextProjection {
  const SqliteWordContextProjection(this._db, this._ownerId);

  final LocalDatabase _db;
  final String _ownerId;

  Future<bool> contains(String materialId) async =>
      (await _db
          .customSelect(
            '''SELECT 1 FROM dictionary_remote_context_projections
           WHERE owner_id = ? AND material_id = ?''',
            variables: [
              Variable.withString(_ownerId),
              Variable.withString(materialId),
            ],
          )
          .getSingleOrNull()) !=
      null;

  Future<Map<String, WordContextProjection>> load() async {
    final rows = await _db
        .customSelect(
          '''SELECT material_id, subtitle_version, input_key, payload_json
         FROM dictionary_remote_context_projections WHERE owner_id = ?''',
          variables: [Variable.withString(_ownerId)],
        )
        .get();
    return {
      for (final row in rows)
        row.read<String>('material_id'): (
          subtitleVersion: row.read<String>('subtitle_version'),
          inputKey: row.read<String>('input_key'),
          contexts: _decode(row.read<String>('payload_json')),
        ),
    };
  }

  Future<void> replace(
    String materialId,
    String subtitleVersion,
    String inputKey,
    Map<String, List<OriginalWordContext>> contexts,
  ) => _db.customStatement(
    '''INSERT INTO dictionary_remote_context_projections
       (owner_id, material_id, subtitle_version, input_key, payload_json)
       VALUES (?, ?, ?, ?, ?)
       ON CONFLICT (owner_id, material_id) DO UPDATE SET
         subtitle_version = excluded.subtitle_version,
         input_key = excluded.input_key, payload_json = excluded.payload_json''',
    [
      _ownerId,
      materialId,
      subtitleVersion,
      inputKey,
      jsonEncode({
        for (final entry in contexts.entries)
          if (entry.value.isNotEmpty)
            entry.key: [for (final context in entry.value) context.toJson()],
      }),
    ],
  );

  Map<String, List<OriginalWordContext>> _decode(String payload) {
    final decoded = jsonDecode(payload) as Map<String, dynamic>;
    return {
      for (final entry in decoded.entries)
        entry.key: [
          for (final value in entry.value as List<dynamic>)
            ?OriginalWordContext.tryParse(value),
        ],
    };
  }
}

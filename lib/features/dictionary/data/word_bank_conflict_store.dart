import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/db/local_database.dart';

typedef WordBankChange = ({
  String word,
  String payload,
  int savedAtMs,
  int revision,
  String opId,
});

typedef WordBankConflict = ({
  WordBankChange local,
  WordBankChange remote,
  int recordedAtMs,
});

/// Account-local journal. Conflict and canonical update are atomic. A retry
/// is a new explicit user intent against the observed canonical revision.
final class WordBankConflictStore {
  const WordBankConflictStore(this.db, this.ownerId);
  final LocalDatabase db;
  final String ownerId;

  static Map<String, Object> _encode(WordBankChange v) => {
    'word': v.word,
    'payload': v.payload,
    'savedAtMs': v.savedAtMs,
    'revision': v.revision,
    'opId': v.opId,
  };
  static WordBankChange _decode(String json) {
    final v = jsonDecode(json) as Map<String, dynamic>;
    return (
      word: v['word'] as String,
      payload: v['payload'] as String,
      savedAtMs: v['savedAtMs'] as int,
      revision: v['revision'] as int,
      opId: v['opId'] as String,
    );
  }

  Future<void> accept(WordBankChange local, WordBankChange remote) async {
    if (local.word != remote.word ||
        local.opId == remote.opId ||
        remote.revision < local.revision) {
      throw const FormatException('Invalid word conflict');
    }
    await db.transaction(() async {
      final row = await db
          .customSelect(
            'SELECT * FROM dictionary_saved_words WHERE word=? AND op_id=? AND pending!=0',
            variables: [
              Variable.withString(local.word),
              Variable.withString(local.opId),
            ],
          )
          .getSingleOrNull();
      if (row == null || row.read<int>('revision') > remote.revision) return;
      // The exact current operation, rather than stale caller data, is preserved.
      final current = (
        word: local.word,
        payload: row.read<String>('payload_json'),
        savedAtMs: row.read<int>('saved_at_ms'),
        revision: row.read<int>('revision'),
        opId: local.opId,
      );
      if (current.payload != remote.payload) {
        await db.customStatement(
          'INSERT INTO dictionary_word_conflicts(owner_id,op_id,word,local_json,remote_json,recorded_at_ms) VALUES(?,?,?,?,?,?)',
          [
            ownerId,
            current.opId,
            current.word,
            jsonEncode(_encode(current)),
            jsonEncode(_encode(remote)),
            DateTime.now().millisecondsSinceEpoch,
          ],
        );
      }
      await db.customStatement(
        'UPDATE dictionary_saved_words SET revision=?,pending=0,op_id=?,payload_json=?,saved_at_ms=? WHERE word=? AND op_id=?',
        [
          remote.revision,
          remote.opId,
          remote.payload,
          remote.savedAtMs,
          local.word,
          local.opId,
        ],
      );
    });
  }

  Future<List<WordBankConflict>> list({int limit = 50}) async {
    if (limit < 1 || limit > 100) throw ArgumentError.value(limit);
    final rows = await db
        .customSelect(
          'SELECT * FROM dictionary_word_conflicts WHERE owner_id=? ORDER BY recorded_at_ms,op_id LIMIT ?',
          variables: [Variable.withString(ownerId), Variable.withInt(limit)],
        )
        .get();
    return rows
        .map(
          (r) => (
            local: _decode(r.read<String>('local_json')),
            remote: _decode(r.read<String>('remote_json')),
            recordedAtMs: r.read<int>('recorded_at_ms'),
          ),
        )
        .toList(growable: false);
  }

  /// No automatic resurrection. If the canonical row or another local edit
  /// changed since the conflict was shown, require a fresh explicit edit.
  Future<bool> retry(String opId) => db.transaction(() async {
    final row = await db
        .customSelect(
          'SELECT * FROM dictionary_word_conflicts WHERE owner_id=? AND op_id=?',
          variables: [Variable.withString(ownerId), Variable.withString(opId)],
        )
        .getSingleOrNull();
    if (row == null) return false;
    final local = _decode(row.read<String>('local_json')),
        remote = _decode(row.read<String>('remote_json'));
    final updated = await db.customUpdate(
      'UPDATE dictionary_saved_words SET payload_json=?,saved_at_ms=?,pending=1,op_id=lower(hex(randomblob(16))) WHERE word=? AND pending=0 AND revision=? AND op_id=? AND payload_json=?',
      variables: [
        Variable.withString(local.payload),
        Variable.withInt(DateTime.now().millisecondsSinceEpoch),
        Variable.withString(local.word),
        Variable.withInt(remote.revision),
        Variable.withString(remote.opId),
        Variable.withString(remote.payload),
      ],
    );
    if (updated != 1) return false;
    await dismiss(opId);
    return true;
  });

  Future<void> dismiss(String opId) => db.customStatement(
    'DELETE FROM dictionary_word_conflicts WHERE owner_id=? AND op_id=?',
    [ownerId, opId],
  );
}

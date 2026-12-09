import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';

import '../../../core/db/local_database.dart';
import '../../subtitles/domain/subtitle_models.dart';
import '../domain/dictionary_word_normalizer.dart';
import '../domain/original_context_matcher.dart';
import '../domain/original_word_context.dart';
import '../domain/saved_dictionary_word.dart';
import '../domain/word.dart';
import 'dictionary_repository.dart';
import 'mapper/word_mapper.dart';
import 'model/word_response_dto.dart';
import 'sqlite_word_context_projection.dart';

typedef WordBankChange = ({
  String word,
  String payload,
  int savedAtMs,
  int revision,
  String opId,
});

typedef WordBankContextChange = ({
  String word,
  String contextId,
  String payload,
});

final class WordBankRepository {
  const WordBankRepository(this._database, {this.ownerId = 'local-default'});

  static String contextIdForPayload(String payload, {String? word}) =>
      _contextId(payload, word: word);

  static bool validContextId(String word, String payload, String id) =>
      id.isNotEmpty &&
      (_contextId(payload, word: word) == id || _contextId(payload) == id);

  /// Migrate only the exact pending legacy row, before retrying publication.
  /// Existing acknowledged rows and other words/accounts remain untouched.
  Future<bool> rekeyPendingContext(WordBankContextChange change) =>
      _database.transaction(() async {
        final next = _contextId(change.payload, word: change.word);
        if (next.isEmpty ||
            next == change.contextId ||
            _contextId(change.payload) != change.contextId) {
          return false;
        }
        final old = await _database
            .customSelect(
              'SELECT created_at_ms FROM dictionary_word_contexts WHERE owner_id=? AND word=? AND context_id=? AND pending=1 AND payload_json=?',
              variables: [
                Variable.withString(ownerId),
                Variable.withString(change.word),
                Variable.withString(change.contextId),
                Variable.withString(change.payload),
              ],
            )
            .getSingleOrNull();
        if (old == null) return false;
        final existing = await _database
            .customSelect(
              'SELECT payload_json FROM dictionary_word_contexts WHERE owner_id=? AND word=? AND context_id=?',
              variables: [
                Variable.withString(ownerId),
                Variable.withString(change.word),
                Variable.withString(next),
              ],
            )
            .getSingleOrNull();
        if (existing != null &&
            existing.read<String>('payload_json') != change.payload) {
          return false;
        }
        await _database.customStatement(
          'INSERT OR IGNORE INTO dictionary_word_contexts (owner_id,word,context_id,payload_json,pending,created_at_ms) VALUES (?,?,?,?,1,?)',
          [
            ownerId,
            change.word,
            next,
            change.payload,
            old.read<int>('created_at_ms'),
          ],
        );
        await _database.customStatement(
          'DELETE FROM dictionary_word_contexts WHERE owner_id=? AND word=? AND context_id=? AND pending=1 AND payload_json=?',
          [ownerId, change.word, change.contextId, change.payload],
        );
        return true;
      });

  final LocalDatabase _database;
  final String ownerId;

  SqliteWordContextProjection get _remoteProjections =>
      SqliteWordContextProjection(_database, ownerId);

  Future<List<SavedDictionaryWord>> list() => _database.transaction(() async {
    final saved = await _snapshotEntries();
    if (saved.isEmpty) return saved;
    final projections = await _remoteProjections.load();
    if (projections.isEmpty) return saved;
    return [
      for (final entry in saved)
        SavedDictionaryWord(
          word: entry.word,
          originalContexts: [
            for (final context in entry.originalContexts)
              if (!projections.containsKey(context.materialId)) context,
            for (final projection in projections.values)
              ...?projection.contexts[normalizeOriginalContextWord(entry.key)],
          ],
        ),
    ];
  });

  Future<
    ({
      List<SavedDictionaryWord> snapshots,
      Map<String, WordContextProjection> projections,
    })
  >
  remoteContextInputs() => _database.transaction(
    () async => (
      snapshots: await _snapshotEntries(),
      projections: await _remoteProjections.load(),
    ),
  );

  Future<void> replaceRemoteContexts(
    String materialId,
    String subtitleVersion,
    String inputKey,
    Map<String, List<OriginalWordContext>> contexts,
  ) => _remoteProjections.replace(
    materialId,
    subtitleVersion,
    inputKey,
    contexts,
  );

  Future<bool> hasRemoteContextProjection(String payload) async {
    final context = OriginalWordContext.tryParse(jsonDecode(payload));
    return context != null &&
        await _remoteProjections.contains(context.materialId);
  }

  Future<List<SavedDictionaryWord>> _snapshotEntries() async {
    final rows = await _database.customSelect('''
      SELECT word, payload_json FROM dictionary_saved_words
      WHERE payload_json != '' ORDER BY saved_at_ms DESC, word ASC
    ''').get();
    if (rows.isEmpty) return const [];
    final contexts = await _loadContextRows(
      words: rows.map((row) => row.read<String>('word')).toSet(),
    );
    return [
      for (final row in rows)
        _withContexts(
          decodeSavedEntry(row.read<String>('payload_json')),
          contexts[row.read<String>('word')] ?? const [],
        ),
    ];
  }

  Future<void> save(Word word, {OriginalWordContext? context}) =>
      _database.transaction(() async {
        final key = normalizeDictionaryWord(word.word);
        if (key.isEmpty || key.length > 128) {
          throw ArgumentError.value(word.word, 'word');
        }
        final existing = await _database
            .customSelect(
              'SELECT payload_json FROM dictionary_saved_words WHERE word = ?',
              variables: [Variable.withString(key)],
            )
            .getSingleOrNull();
        final existingPayload = existing?.read<String>('payload_json');
        final oldEntry = existingPayload == null || existingPayload.isEmpty
            ? null
            : decodeSavedEntry(existingPayload);
        final matches = await _findSubtitleContexts({key});
        final contexts = _uniqueContexts([
          ...?oldEntry?.originalContexts,
          ...?matches[normalizeOriginalContextWord(key)],
          ?context,
        ]);
        await _insertContexts(key, contexts, pending: true);
        final payload = _payload(
          word,
          oldEntry?.originalContext ??
              (contexts.isEmpty ? null : contexts.first),
        );
        _validatePayload(payload);
        await _database.customStatement(
          '''
          INSERT INTO dictionary_saved_words (word, payload_json, saved_at_ms, pending, op_id)
          VALUES (?, ?, ?, 1, lower(hex(randomblob(16))))
          ON CONFLICT(word) DO UPDATE SET payload_json = excluded.payload_json,
            saved_at_ms = excluded.saved_at_ms, pending = 1, op_id = excluded.op_id
          ''',
          [key, payload, DateTime.now().millisecondsSinceEpoch],
        );
      });

  /// Adds a subtitle sentence without changing dictionary data or saved order.
  Future<bool> attachContext(String word, OriginalWordContext context) async {
    final key = normalizeDictionaryWord(word);
    if (key.isEmpty ||
        !context.isPlayableRange ||
        context.english.trim().isEmpty) {
      return false;
    }
    return _database.transaction(() async {
      final row = await _database
          .customSelect(
            'SELECT payload_json FROM dictionary_saved_words WHERE word = ? AND payload_json != ?',
            variables: [Variable.withString(key), Variable.withString('')],
          )
          .getSingleOrNull();
      if (row == null) return false;
      final exists = await _contextExists(key, context);
      if (exists) return false;
      await _insertContexts(key, [context], pending: true);
      final payload = row.read<String>('payload_json');
      final saved = decodeSavedEntry(payload);
      if (saved.originalContext == null) {
        final updated = _payload(saved.word, context);
        _validatePayload(updated);
        await _database.customStatement(
          '''
          UPDATE dictionary_saved_words
          SET payload_json = ?, pending = 1, op_id = lower(hex(randomblob(16)))
          WHERE word = ? AND payload_json = ? AND payload_json != ''
          ''',
          [updated, key, payload],
        );
      }
      return true;
    });
  }

  Future<void> remove(String word) => _edit(word, '');

  Future<void> _edit(String word, String payload) {
    final key = normalizeDictionaryWord(word);
    if (key.isEmpty || key.length > 128) {
      throw ArgumentError.value(word, 'word');
    }
    _validatePayload(payload);
    return _database.customStatement(
      '''
      INSERT INTO dictionary_saved_words (word, payload_json, saved_at_ms, pending, op_id)
      VALUES (?, ?, ?, 1, lower(hex(randomblob(16))))
      ON CONFLICT(word) DO UPDATE SET payload_json = excluded.payload_json,
        saved_at_ms = excluded.saved_at_ms, pending = 1, op_id = excluded.op_id
      ''',
      [key, payload, DateTime.now().millisecondsSinceEpoch],
    );
  }

  Future<List<({WordBankChange change, bool migrated})>> pending() async {
    final rows = await _database.customSelect('''
      SELECT * FROM dictionary_saved_words WHERE pending != 0
      ORDER BY saved_at_ms, word LIMIT 20
    ''').get();
    return [
      for (final row in rows)
        (
          change: (
            word: row.read<String>('word'),
            payload: row.read<String>('payload_json'),
            savedAtMs: row.read<int>('saved_at_ms'),
            revision: row.read<int>('revision'),
            opId: row.read<String>('op_id'),
          ),
          migrated: row.read<int>('pending') == 2,
        ),
    ];
  }

  Future<List<WordBankContextChange>> pendingContexts({int limit = 100}) async {
    final rows = await _database
        .customSelect(
          '''SELECT word, context_id, payload_json FROM dictionary_word_contexts
         WHERE owner_id = ? AND pending = 1 ORDER BY word, created_at_ms, context_id
         LIMIT ?''',
          variables: [Variable.withString(ownerId), Variable.withInt(limit)],
        )
        .get();
    return [
      for (final row in rows)
        (
          word: row.read<String>('word'),
          contextId: row.read<String>('context_id'),
          payload: row.read<String>('payload_json'),
        ),
    ];
  }

  Future<void> acknowledgeContext(WordBankContextChange change) =>
      _database.customStatement(
        '''UPDATE dictionary_word_contexts SET pending = 0
           WHERE owner_id = ? AND word = ? AND context_id = ?''',
        [ownerId, change.word, change.contextId],
      );

  Future<({Set<String> words, Set<String> contexts})>
  acknowledgedIdentities() async {
    final words = await _database
        .customSelect(
          'SELECT word FROM dictionary_saved_words WHERE pending = 0',
        )
        .get();
    final contexts = await _database
        .customSelect(
          'SELECT context_id FROM dictionary_word_contexts WHERE owner_id = ? AND pending = 0',
          variables: [Variable.withString(ownerId)],
        )
        .get();
    return (
      words: words.map((row) => row.read<String>('word')).toSet(),
      contexts: contexts.map((row) => row.read<String>('context_id')).toSet(),
    );
  }

  /// Commit a fully decoded baseline as one local transaction. Merge contexts
  /// first so migrated legacy copies do not enqueue already-known cloud rows.
  Future<bool> applyV2Baseline(
    List<WordBankChange> words,
    List<WordBankContextChange> contexts, {
    required bool queueLegacy,
  }) => _database.transaction(() async {
    final changed = await merge(words);
    final contextChanged = await mergeContexts(contexts);
    await retainLegacyContexts(words, pending: queueLegacy);
    return changed || contextChanged;
  });

  Future<bool> mergeContexts(Iterable<WordBankContextChange> changes) =>
      _database.transaction(() async {
        var updated = false;
        for (final change in changes) {
          if (normalizeDictionaryWord(change.word) != change.word ||
              !validContextId(change.word, change.payload, change.contextId)) {
            continue;
          }
          final inserted = await _database.customUpdate(
            '''INSERT INTO dictionary_word_contexts
               (owner_id, word, context_id, payload_json, pending, created_at_ms)
               VALUES (?, ?, ?, ?, 0, ?)
               ON CONFLICT(owner_id, word, context_id) DO UPDATE SET
                 payload_json = excluded.payload_json
               WHERE dictionary_word_contexts.pending = 0
                 AND dictionary_word_contexts.payload_json != excluded.payload_json''',
            variables: [
              Variable.withString(ownerId),
              Variable.withString(change.word),
              Variable.withString(change.contextId),
              Variable.withString(change.payload),
              Variable.withInt(DateTime.now().millisecondsSinceEpoch),
            ],
          );
          updated = updated || inserted > 0;
        }
        return updated;
      });

  /// Applies a hard remote deletion without overwriting local pending edits.
  Future<bool> removeRemoteWord(String word) => _database.transaction(() async {
    if (normalizeDictionaryWord(word) != word) return false;
    final deleted = await _database.customUpdate(
      'DELETE FROM dictionary_saved_words WHERE word = ? AND pending = 0',
      variables: [Variable.withString(word)],
    );
    if (deleted == 0) return false;
    await _database.customUpdate(
      '''DELETE FROM dictionary_word_contexts
         WHERE owner_id = ? AND word = ? AND pending = 0''',
      variables: [Variable.withString(ownerId), Variable.withString(word)],
    );
    return true;
  });

  /// Word and context have independent V3 journal identities.
  Future<bool> removeV3RemoteWord(String word) async {
    if (normalizeDictionaryWord(word) != word) {
      return false;
    }
    return await _database.customUpdate(
          'DELETE FROM dictionary_saved_words WHERE word=? AND pending=0',
          variables: [Variable.withString(word)],
        ) >
        0;
  }

  Future<void> stageV3Recovery(String projectId, String cloudUid) =>
      _database.transaction(() async {
        await _database.customStatement(
          'DELETE FROM sync_v3_word_recovery_candidates WHERE project_id=? AND local_uid=? AND cloud_owner_uid=?',
          [projectId, ownerId, cloudUid],
        );
        await _database.customStatement(
          '''
      INSERT INTO sync_v3_word_recovery_candidates(project_id,local_uid,cloud_owner_uid,entity_scope,entity_id,payload_json,revision,op_id)
      SELECT ?,?,?,'wordBank',word,payload_json,revision,op_id FROM dictionary_saved_words WHERE pending=0
    ''',
          [projectId, ownerId, cloudUid],
        );
        await _database.customStatement(
          '''
      INSERT INTO sync_v3_word_recovery_candidates(project_id,local_uid,cloud_owner_uid,entity_scope,entity_id,payload_json,revision,op_id)
      SELECT ?,?,?,'wordContexts',context_id,payload_json,NULL,NULL FROM dictionary_word_contexts WHERE owner_id=? AND pending=0
    ''',
          [projectId, ownerId, cloudUid, ownerId],
        );
      });
  Future<void> markV3RecoverySeen(
    String projectId,
    String cloudUid,
    String scope,
    String id,
  ) => _database.customStatement(
    'DELETE FROM sync_v3_word_recovery_candidates WHERE project_id=? AND local_uid=? AND cloud_owner_uid=? AND entity_scope=? AND entity_id=?',
    [projectId, ownerId, cloudUid, scope, id],
  );
  Future<bool> completeV3Recovery(String projectId, String cloudUid) =>
      _database.transaction(() async {
        final key = [
          Variable.withString(projectId),
          Variable.withString(ownerId),
          Variable.withString(cloudUid),
        ];
        final words = await _database.customUpdate('''
      DELETE FROM dictionary_saved_words AS w WHERE w.pending=0 AND EXISTS (
        SELECT 1 FROM sync_v3_word_recovery_candidates c
        WHERE c.project_id=? AND c.local_uid=? AND c.cloud_owner_uid=?
        AND c.entity_scope='wordBank' AND c.entity_id=w.word
        AND c.payload_json=w.payload_json AND c.revision=w.revision AND c.op_id=w.op_id)
    ''', variables: key);
        final contexts = await _database.customUpdate(
          '''
      DELETE FROM dictionary_word_contexts AS w WHERE w.owner_id=? AND w.pending=0 AND EXISTS (
        SELECT 1 FROM sync_v3_word_recovery_candidates c
        WHERE c.project_id=? AND c.local_uid=? AND c.cloud_owner_uid=?
        AND c.entity_scope='wordContexts' AND c.entity_id=w.context_id AND c.payload_json=w.payload_json)
    ''',
          variables: [Variable.withString(ownerId), ...key],
        );
        await _database.customStatement(
          'DELETE FROM sync_v3_word_recovery_candidates WHERE project_id=? AND local_uid=? AND cloud_owner_uid=?',
          [projectId, ownerId, cloudUid],
        );
        return words + contexts > 0;
      });

  /// Removes a hard-deleted remote context while retaining queued local edits.
  Future<bool> removeRemoteContext(String contextId) async {
    if (contextId.isEmpty) return false;
    final deleted = await _database.customUpdate(
      '''DELETE FROM dictionary_word_contexts
         WHERE owner_id = ? AND context_id = ? AND pending = 0''',
      variables: [Variable.withString(ownerId), Variable.withString(contextId)],
    );
    return deleted > 0;
  }

  /// Imports legacy single-context payloads and queues their normalized copies.
  Future<void> retainLegacyContexts(
    Iterable<WordBankChange> changes, {
    required bool pending,
  }) async {
    for (final change in changes) {
      if (change.payload.isEmpty) continue;
      final legacy = decodeSavedEntry(change.payload).originalContext;
      if (legacy != null) {
        await _insertContexts(change.word, [legacy], pending: pending);
      }
    }
  }

  /// Idempotently expands each saved word with all matching local subtitle cues.
  Future<bool> backfillContextsFromSubtitles({required bool queueForUpload}) =>
      _database.transaction(() async {
        final scan = await _database
            .customSelect(
              '''SELECT source_revision, processed_revision
                 FROM dictionary_context_scan_state WHERE owner_id = ?''',
              variables: [Variable.withString(ownerId)],
            )
            .getSingleOrNull();
        final sourceRevision = scan?.read<int>('source_revision') ?? 0;
        final processedRevision = scan?.read<int>('processed_revision') ?? -1;
        if (sourceRevision == processedRevision) return false;

        final rows = await _database.customSelect('''
          SELECT word, payload_json FROM dictionary_saved_words
          WHERE payload_json != '' ORDER BY word
        ''').get();
        if (rows.isEmpty) {
          await _markContextScanProcessed(sourceRevision);
          return false;
        }
        final words = <String, Word>{};
        for (final row in rows) {
          final saved = decodeSavedEntry(row.read<String>('payload_json'));
          words[row.read<String>('word')] = saved.word;
        }
        final matches = await _findSubtitleContexts(words.keys.toSet());
        var updated = false;
        for (final entry in words.entries) {
          final contexts =
              matches[normalizeOriginalContextWord(entry.key)] ??
              const <OriginalWordContext>[];
          updated =
              await _insertContexts(
                entry.key,
                contexts,
                pending: queueForUpload,
              ) ||
              updated;
        }
        await _markContextScanProcessed(sourceRevision);
        return updated;
      });

  Future<void> acknowledge(WordBankChange change, int revision) =>
      _database.customStatement(
        '''
        UPDATE dictionary_saved_words SET revision = max(revision, ?),
          pending = CASE WHEN op_id = ? THEN 0 ELSE pending END
        WHERE word = ?
        ''',
        [revision, change.opId, change.word],
      );

  Future<void> acceptConflict(WordBankChange local, WordBankChange remote) =>
      _database.customStatement(
        '''
        UPDATE dictionary_saved_words
        SET revision = ?, pending = 0, op_id = ?, payload_json = ?, saved_at_ms = ?
        WHERE word = ? AND op_id = ?
        ''',
        [
          remote.revision,
          remote.opId,
          remote.payload,
          remote.savedAtMs,
          local.word,
          local.opId,
        ],
      );

  /// A user edit waiting for upload wins over a pull. A v11 import only
  /// fills missing remote words, so a previous remote removal survives upgrade.
  Future<bool> merge(Iterable<WordBankChange> changes) =>
      _database.transaction(() async {
        var updated = false;
        for (final change in changes) {
          final count = await _database.customUpdate(
            '''
            INSERT INTO dictionary_saved_words
              (word, payload_json, saved_at_ms, revision, pending, op_id)
            VALUES (?, ?, ?, ?, 0, ?)
            ON CONFLICT(word) DO UPDATE SET payload_json = excluded.payload_json,
              saved_at_ms = excluded.saved_at_ms, revision = excluded.revision,
              pending = 0, op_id = excluded.op_id
            WHERE dictionary_saved_words.pending != 1
              AND dictionary_saved_words.revision < excluded.revision
            ''',
            variables: [
              Variable.withString(change.word),
              Variable.withString(change.payload),
              Variable.withInt(change.savedAtMs),
              Variable.withInt(change.revision),
              Variable.withString(change.opId),
            ],
          );
          if (count > 0) {
            updated = true;
            await _markContextScanDirty();
          }
        }
        return updated;
      });

  Future<bool> _contextExists(String word, OriginalWordContext context) async {
    final row = await _database
        .customSelect(
          '''SELECT 1 AS found FROM dictionary_word_contexts
             WHERE owner_id = ? AND word = ? AND context_id IN (?, ?) LIMIT 1''',
          variables: [
            Variable.withString(ownerId),
            Variable.withString(word),
            Variable.withString(_contextIdFor(context)),
            Variable.withString(_contextIdFor(context, word: word)),
          ],
        )
        .getSingleOrNull();
    return row != null;
  }

  Future<bool> _insertContexts(
    String word,
    Iterable<OriginalWordContext> contexts, {
    required bool pending,
  }) async {
    var insertedAny = false;
    for (final context in _uniqueContexts(contexts)) {
      if (!context.isPlayableRange || context.english.trim().isEmpty) continue;
      if (await _contextExists(word, context)) continue;
      final payload = jsonEncode(context.toJson());
      final inserted = await _database.customInsert(
        '''INSERT OR IGNORE INTO dictionary_word_contexts
           (owner_id, word, context_id, payload_json, pending, created_at_ms)
           VALUES (?, ?, ?, ?, ?, ?)''',
        variables: [
          Variable.withString(ownerId),
          Variable.withString(word),
          Variable.withString(_contextIdFor(context, word: word)),
          Variable.withString(payload),
          Variable.withInt(pending ? 1 : 0),
          Variable.withInt(DateTime.now().millisecondsSinceEpoch),
        ],
      );
      insertedAny = insertedAny || inserted > 0;
    }
    return insertedAny;
  }

  Future<Map<String, List<OriginalWordContext>>> _loadContextRows({
    required Set<String> words,
  }) async {
    if (words.isEmpty) return const {};
    final rows = await _database
        .customSelect(
          '''SELECT word, payload_json FROM dictionary_word_contexts
         WHERE owner_id = ? ORDER BY word, created_at_ms, context_id''',
          variables: [Variable.withString(ownerId)],
        )
        .get();
    final requested = <String, List<OriginalWordContext>>{};
    for (final row in rows) {
      final word = row.read<String>('word');
      if (!words.contains(word)) continue;
      final context = OriginalWordContext.tryParse(
        jsonDecode(row.read<String>('payload_json')),
      );
      if (context != null) {
        requested.putIfAbsent(word, () => []).add(context);
      }
    }
    return requested;
  }

  Future<Map<String, List<OriginalWordContext>>> _findSubtitleContexts(
    Set<String> words,
  ) async {
    if (words.isEmpty) return const {};
    final rows = await _database
        .customSelect(
          '''SELECT t.id, t.owner_id, t.material_id, t.language_tag,
                t.source_name, t.revision, t.offset_ms, t.selection_mode,
                t.is_selected, m.title AS material_title,
                c.cue_id, c.sequence, c.start_ms, c.end_ms, c.text,
                c.ordinal
         FROM subtitle_tracks t
         JOIN materials m ON m.owner_id = t.owner_id AND m.id = t.material_id
         JOIN subtitle_cues c ON c.owner_id = t.owner_id AND c.track_id = t.id
         WHERE t.owner_id = ? AND
           (lower(t.language_tag) = 'en' OR lower(t.language_tag) LIKE 'en-%'
            OR lower(t.language_tag) = 'zh' OR lower(t.language_tag) LIKE 'zh-%')
         ORDER BY t.material_id, t.id, c.ordinal''',
          variables: [Variable.withString(ownerId)],
        )
        .get();
    final tracks = <String, _ContextTrackBuilder>{};
    final titles = <String, String>{};
    for (final row in rows) {
      final trackId = row.read<String>('id');
      final materialId = row.read<String>('material_id');
      titles[materialId] = row.read<String>('material_title');
      final track = tracks.putIfAbsent(
        trackId,
        () => _ContextTrackBuilder(
          id: trackId,
          ownerId: row.read<String>('owner_id'),
          materialId: materialId,
          languageTag: row.read<String>('language_tag'),
          sourceName: row.read<String>('source_name'),
          revision: row.read<int>('revision'),
          offsetMs: row.read<int>('offset_ms'),
          selectionMode: SubtitleSelectionMode.values.byName(
            row.read<String>('selection_mode'),
          ),
          isSelected: row.read<int>('is_selected') == 1,
        ),
      );
      track.cues.add(
        SubtitleCue(
          id: row.read<String>('cue_id'),
          sequence: row.read<int>('sequence'),
          startMs: row.read<int>('start_ms'),
          endMs: row.read<int>('end_ms'),
          text: row.read<String>('text'),
        ),
      );
    }
    return const OriginalContextMatcher().match(
      words: words,
      tracks: [for (final track in tracks.values) track.build()],
      materialTitles: titles,
    );
  }

  Future<void> _markContextScanDirty() => _database.customStatement(
    '''INSERT INTO dictionary_context_scan_state
       (owner_id, source_revision, processed_revision) VALUES (?, 1, 0)
       ON CONFLICT(owner_id) DO UPDATE SET source_revision = source_revision + 1''',
    [ownerId],
  );

  Future<void> _markContextScanProcessed(int sourceRevision) =>
      _database.customStatement(
        '''INSERT INTO dictionary_context_scan_state
           (owner_id, source_revision, processed_revision) VALUES (?, ?, ?)
           ON CONFLICT(owner_id) DO UPDATE SET processed_revision = ?
           WHERE source_revision = ?''',
        [
          ownerId,
          sourceRevision,
          sourceRevision,
          sourceRevision,
          sourceRevision,
        ],
      );

  Future<bool> hasDirtyContextScan() async =>
      (await _database
          .customSelect(
            '''SELECT 1 FROM dictionary_context_scan_state
           WHERE owner_id = ? AND source_revision != processed_revision LIMIT 1''',
            variables: [Variable.withString(ownerId)],
          )
          .getSingleOrNull()) !=
      null;
}

final class _ContextTrackBuilder {
  _ContextTrackBuilder({
    required this.id,
    required this.ownerId,
    required this.materialId,
    required this.languageTag,
    required this.sourceName,
    required this.revision,
    required this.offsetMs,
    required this.selectionMode,
    required this.isSelected,
  });

  final String id;
  final String ownerId;
  final String materialId;
  final String languageTag;
  final String sourceName;
  final int revision;
  final int offsetMs;
  final SubtitleSelectionMode selectionMode;
  final bool isSelected;
  final List<SubtitleCue> cues = [];

  SubtitleTrack build() => SubtitleTrack(
    id: id,
    ownerId: ownerId,
    materialId: materialId,
    languageTag: languageTag,
    sourceName: sourceName,
    originalBytes: const [],
    revision: revision,
    offsetMs: offsetMs,
    selectionMode: selectionMode,
    isSelected: isSelected,
    cues: cues,
  );
}

String _payload(Word word, OriginalWordContext? legacyContext) => jsonEncode({
  ...word.toDto().toJson(),
  if (legacyContext != null) 'original_context': legacyContext.toJson(),
});

String _contextId(String payload, {String? word}) {
  final context = OriginalWordContext.tryParse(jsonDecode(payload));
  if (context == null) return '';
  return _contextIdFor(context, word: word);
}

String _contextIdFor(OriginalWordContext context, {String? word}) => sha256
    .convert(
      utf8.encode(
        word == null
            ? context.dedupeKey
            : 'word-context-v2\u0000${normalizeDictionaryWord(word)}\u0000${context.dedupeKey}',
      ),
    )
    .toString();

List<OriginalWordContext> _uniqueContexts(
  Iterable<OriginalWordContext> contexts,
) {
  final unique = <String, OriginalWordContext>{};
  for (final context in contexts) {
    if (!context.isPlayableRange || context.english.trim().isEmpty) continue;
    unique.putIfAbsent(context.dedupeKey, () => context);
  }
  return unique.values.toList(growable: false);
}

SavedDictionaryWord _withContexts(
  SavedDictionaryWord saved,
  Iterable<OriginalWordContext> contexts,
) => SavedDictionaryWord(
  word: saved.word,
  originalContexts: _uniqueContexts([...saved.originalContexts, ...contexts]),
);

void _validatePayload(String payload) {
  if (utf8.encode(payload).length > 500000) {
    throw const FormatException('Word bank entry is too large');
  }
}

SavedDictionaryWord decodeSavedEntry(String payload) {
  final json = jsonDecode(payload) as Map<String, dynamic>;
  return SavedDictionaryWord(
    word: WordResponseDto.fromJson(json).toDomain(),
    originalContext: OriginalWordContext.tryParse(json['original_context']),
  );
}

Word decodeSavedWord(String payload) => decodeSavedEntry(payload).word;

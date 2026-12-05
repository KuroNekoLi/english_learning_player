import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/db/account_scope.dart';
import '../../../core/db/local_database.dart';
import '../../../core/sync/learning_outbox_entry.dart';
import '../../../core/sync/sync_contracts.dart';
import '../../library/data/sqlite_subtitle_track_store.dart';
import '../../subtitles/domain/subtitle_models.dart';
import '../../subtitles/domain/subtitle_timeline.dart';
import '../domain/learning_document.dart';
import '../domain/learning_source.dart';
import '../learning_content_repository.dart';

Object? _canonical(Object? value) {
  if (value is Map<String, Object?>) {
    final keys = value.keys.toList()..sort();
    return {for (final key in keys) key: _canonical(value[key])};
  }
  if (value is List<Object?>) return value.map(_canonical).toList();
  return value;
}

String _documentId(LearningJson payload) =>
    learningHash(['learning-document-v1', _canonical(payload)]);

final class SqliteLearningContentRepository
    implements LearningContentRepository, LearningChangeFeed {
  SqliteLearningContentRepository({
    required this._scope,
    required LocalDatabase database,
    bool Function()? isCurrent,
    int Function()? nowMs,
  }) : _db = database,
       _isCurrent = isCurrent ?? (() => true),
       _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final AccountScope _scope;
  final LocalDatabase _db;
  final bool Function() _isCurrent;
  final int Function() _nowMs;
  final _validator = const LearningContentValidator();
  @override
  Stream<void> get changes => _db
      .tableUpdates(
        const TableUpdateQuery.allOf([
          TableUpdateQuery.onTableName('learning_documents'),
          TableUpdateQuery.onTableName('learning_current'),
          TableUpdateQuery.onTableName('learning_remote_pending'),
          TableUpdateQuery.onTableName('subtitle_tracks'),
        ]),
      )
      .map((_) {});

  @override
  String get ownerId => _scope.ownerId;

  void _check({bool write = false}) {
    if (!_isCurrent()) throw StateError('The selected account has changed.');
    if (write && ownerId != _scope.cloudUid) {
      throw StateError('Learning content is read-only for this account.');
    }
  }

  Future<T> _transaction<T>(
    Future<T> Function() action, {
    bool write = false,
  }) async {
    _check(write: write);
    final result = await _db.transaction(() async {
      _check(write: write);
      final result = await action();
      _check(write: write);
      return result;
    });
    _check(write: write);
    return result;
  }

  Future<List<QueryRow>> _select(String sql, List<String> args) => _db
      .customSelect(sql, variables: args.map(Variable.withString).toList())
      .get();

  Future<
    ({LearningSource source, SubtitleTrack english, SubtitleTrack? chinese})?
  >
  _binding(String materialId) async {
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

  static const _revisionColumns = '''
    d.owner_id, d.material_id, d.document_id, d.generation_key, d.imported_at_ms,
    CASE WHEN c.document_id = d.document_id THEN 1 ELSE 0 END AS selected
  ''';
  static const _revisionJoin = '''
    FROM learning_documents d LEFT JOIN learning_current c
    ON c.owner_id = d.owner_id AND c.material_id = d.material_id
  ''';
  static const _revisionQuery = 'SELECT $_revisionColumns $_revisionJoin';

  LearningRevision _revision(QueryRow row) => LearningRevision(
    materialId: row.read<String>('material_id'),
    documentId: row.read<String>('document_id'),
    generationKey: row.read<String>('generation_key'),
    importedAtMs: row.read<int>('imported_at_ms'),
    isSelected: row.read<int>('selected') == 1,
  );

  Future<QueryRow?> _row(String materialId, {String? documentId}) async {
    final rows = await _select(
      'SELECT d.payload_json, $_revisionColumns $_revisionJoin WHERE d.owner_id = ? AND d.material_id = ? '
      '${documentId == null ? 'AND c.document_id = d.document_id' : 'AND d.document_id = ?'}',
      [ownerId, materialId, ?documentId],
    );
    return rows.singleOrNull;
  }

  Future<void> _point(String materialId, String documentId) async {
    await _db.customStatement(
      '''
      INSERT INTO learning_current(owner_id, material_id, document_id)
      VALUES (?, ?, ?) ON CONFLICT(owner_id, material_id)
      DO UPDATE SET document_id = excluded.document_id
    ''',
      [ownerId, materialId, documentId],
    );
    _db.notifyUpdates({const TableUpdate('learning_current')});
  }

  @override
  Future<LearningRevision> publish(String materialId, List<int> bytes) =>
      _save(materialId, bytes);

  /// Transport-only cache path. The caller verifies authenticated cloud owner,
  /// consent and manifest digest before calling. Never creates an upload job.
  Future<LearningRevision> cacheRemote(
    String materialId,
    List<int> bytes, {
    required String expectedDocumentId,
    required bool selectIfEmpty,
    required Future<bool> Function() authorized,
  }) => _save(
    materialId,
    bytes,
    remoteId: expectedDocumentId,
    selectIfEmpty: selectIfEmpty,
    authorized: authorized,
  );

  Future<LearningRevision> _save(
    String materialId,
    List<int> bytes, {
    String? remoteId,
    bool selectIfEmpty = false,
    Future<bool> Function()? authorized,
  }) async {
    final remote = remoteId != null;
    _check(write: !remote);
    if (bytes.length > maxLearningBytes) {
      throw const LearningValidationException('payloadLimit', 'document');
    }
    final input = List<int>.of(bytes);
    return _transaction(() async {
      await _requireRemoteConsent(authorized);
      final binding = await _binding(materialId);
      if (binding == null) {
        throw const LearningValidationException('missingSubtitle', 'source');
      }
      final document = _validator.validate(input, binding.source);
      final id = _documentId(document.json);
      if (remote) _verifyRemoteIdentity(remoteId, document.json);
      final existing = await _row(materialId, documentId: id);
      // Re-importing a historical version must not silently roll back current.
      if (existing != null) {
        final snapshot = await _snapshot(existing);
        if (!snapshot.canLocate) {
          throw LearningValidationException(
            snapshot.availability.name,
            'document',
          );
        }
        if (await _row(materialId) == null && (!remote || selectIfEmpty)) {
          await _point(materialId, id);
          if (!remote) {
            await LearningOutboxEntry.enqueue(
              db: _db,
              ownerId: ownerId,
              materialId: materialId,
              documentId: id,
              nowMs: _nowMs(),
              newIntent: true,
            );
          }
        }
        if (remote) {
          // Preserve the verified remote representation for subsequent hash
          // cache hits, without changing the canonical document identity or
          // the derived indexes. Never change an unsent local selection.
          final representation = utf8.decode(input);
          if (existing.read<String>('payload_json') != representation &&
              !await _hasSelectedLocalEdit(materialId)) {
            await _db.customStatement(
              'UPDATE learning_documents SET payload_json=? WHERE owner_id=? AND material_id=? AND document_id=?',
              [representation, ownerId, materialId, id],
            );
          }
          await _clearPending(materialId, id);
          await _requireRemoteConsent(authorized);
        }
        return _revision((await _row(materialId, documentId: id))!);
      }
      final payload = remote
          ? utf8.decode(input)
          : jsonEncode(_canonical(document.json));
      await _db.customStatement(
        '''
        INSERT INTO learning_documents (
          owner_id, material_id, document_id, generation_key,
          english_content_hash, english_anchor_hash, chinese_anchor_hash,
          english_track_id, english_track_revision, chinese_track_id,
          chinese_track_revision, payload_json, imported_at_ms
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ''',
        [
          ownerId,
          materialId,
          id,
          document.generationKey,
          document.source.englishContentHash,
          document.source.englishAnchorHash,
          document.source.chineseAnchorHash,
          binding.english.id,
          binding.english.revision,
          binding.chinese?.id,
          binding.chinese?.revision,
          payload,
          _nowMs(),
        ],
      );
      _db.notifyUpdates({const TableUpdate('learning_documents')});
      final items = document.items;
      await _db.batch((batch) {
        for (var i = 0; i < items.length; i++) {
          final item = items[i];
          final itemId = item['itemId'] as String;
          batch.customStatement(
            '''
            INSERT INTO learning_items
              (owner_id, material_id, document_id, item_id, item_ordinal, kind, cefr_estimate)
            VALUES (?, ?, ?, ?, ?, ?, ?)
          ''',
            [
              ownerId,
              materialId,
              id,
              itemId,
              i,
              item['kind'],
              item['cefrEstimate'],
            ],
          );
          final occurrences = item['occurrences'] as List<Object?>;
          for (var j = 0; j < occurrences.length; j++) {
            final spans = document.resolveOccurrence(
              occurrences[j] as LearningJson,
            );
            for (var k = 0; k < spans.length; k++) {
              batch.customStatement(
                '''
                INSERT INTO learning_occurrences
                (owner_id, material_id, document_id, item_id, occurrence_ordinal,
                 span_ordinal, cue_ordinal)
                VALUES (?, ?, ?, ?, ?, ?, ?)
              ''',
                [ownerId, materialId, id, itemId, j, k, spans[k].cueOrdinal],
              );
            }
          }
        }
      });
      if (!remote) {
        await _point(materialId, id);
        await LearningOutboxEntry.enqueue(
          db: _db,
          ownerId: ownerId,
          materialId: materialId,
          documentId: id,
          nowMs: _nowMs(),
        );
      } else if (selectIfEmpty && await _row(materialId) == null) {
        await _point(materialId, id);
      }
      if (remote) await _clearPending(materialId, id);
      await _requireRemoteConsent(authorized);
      return _revision((await _row(materialId, documentId: id))!);
    }, write: !remote);
  }

  Future<void> _requireRemoteConsent(
    Future<bool> Function()? authorized,
  ) async {
    if (authorized != null && !await authorized()) {
      throw const SyncFailure(
        SyncFailureKind.permissionDenied,
        'consent_required',
      );
    }
  }

  void _verifyRemoteIdentity(String documentId, LearningJson payload) {
    // Transport verifies the original byte SHA-256; semantic identity is
    // computed independently from canonical, schema-validated JSON.
    if (_documentId(payload) != documentId) {
      throw const LearningValidationException('documentIdMismatch', 'document');
    }
  }

  Future<void> _clearPending(String materialId, String documentId) =>
      _db.customStatement(
        'DELETE FROM learning_remote_pending WHERE owner_id=? AND material_id=? AND document_id=?',
        [ownerId, materialId, documentId],
      );

  /// Pending payloads are not published learning documents and cannot be used
  /// for playback. The remote transport rechecks the manifest digest on retry.
  Future<List<int>?> pendingRemoteBytes(String materialId, String documentId) =>
      _transaction(() async {
        final rows = await _select(
          'SELECT payload_bytes FROM learning_remote_pending WHERE owner_id=? AND material_id=? AND document_id=?',
          [ownerId, materialId, documentId],
        );
        return rows.isEmpty
            ? null
            : rows.single.read<Uint8List>('payload_bytes').toList();
      });

  Future<void> rememberRemotePending(
    String materialId,
    List<int> bytes, {
    required String documentId,
    required String reason,
    required Future<bool> Function() authorized,
  }) async {
    final input = List<int>.of(bytes);
    final payload = _validator.decode(input);
    _verifyRemoteIdentity(documentId, payload);
    if (!const {
      'missingSubtitle',
      'realign',
      'regenerate',
      'translationChanged',
    }.contains(reason)) {
      throw const LearningValidationException('invalidPendingReason', 'source');
    }
    await _transaction(() async {
      await _requireRemoteConsent(authorized);
      final materials = await _select(
        'SELECT id FROM materials WHERE owner_id=? AND id=?',
        [ownerId, materialId],
      );
      if (materials.isEmpty) return;
      await _db.customStatement(
        """
        INSERT INTO learning_remote_pending(owner_id,material_id,document_id,payload_bytes,reason,received_at_ms)
        VALUES (?,?,?,?,?,?) ON CONFLICT(owner_id,material_id,document_id)
        DO UPDATE SET reason=excluded.reason,payload_bytes=excluded.payload_bytes
      """,
        [
          ownerId,
          materialId,
          documentId,
          Uint8List.fromList(input),
          reason,
          _nowMs(),
        ],
      );
      _db.notifyUpdates({const TableUpdate('learning_remote_pending')});
      await _requireRemoteConsent(authorized);
    });
  }

  /// Only initialize an empty local selection. The newest validated generation
  /// is a display default, not a cloud conflict-resolution or overwrite rule.
  Future<void> selectInitialRemoteRevision(
    String materialId,
    List<String> documentIds, {
    required Future<bool> Function() authorized,
  }) => _transaction(() async {
    await _requireRemoteConsent(authorized);
    if (await _row(materialId) != null) return;
    String? selectedId;
    DateTime? newest;
    for (final id in documentIds.toSet()) {
      final row = await _row(materialId, documentId: id);
      if (row == null) continue;
      final snapshot = await _snapshot(row);
      if (!snapshot.canLocate) continue;
      final generation =
          snapshot.payload!['generation'] as Map<String, Object?>;
      final generated = DateTime.parse(generation['generatedAt'] as String);
      if (newest == null ||
          generated.isAfter(newest) ||
          (generated == newest && id.compareTo(selectedId!) > 0)) {
        newest = generated;
        selectedId = id;
      }
    }
    if (selectedId != null) await _point(materialId, selectedId);
    await _requireRemoteConsent(authorized);
  });

  // Only unsent edits to the selected revision defer a cloud overwrite.
  Future<bool> _hasSelectedLocalEdit(String materialId) async {
    final rows = await _select(
      r"""
      SELECT 1 FROM sync_outbox j JOIN learning_current c
        ON c.owner_id=j.owner_id AND c.material_id=j.entity_id
      WHERE j.owner_id=? AND j.entity_id=? AND j.entity_type='learning'
        AND j.state!='completed'
        AND json_extract(j.payload_json,'$.documentId')=c.document_id
      LIMIT 1
    """,
      [ownerId, materialId],
    );
    return rows.isNotEmpty;
  }

  Future<void> _recordCloudCurrent(String materialId, String documentId) =>
      _db.customStatement(
        """
        INSERT INTO learning_cloud_current(owner_id,material_id,document_id)
        VALUES (?,?,?) ON CONFLICT(owner_id,material_id)
        DO UPDATE SET document_id=excluded.document_id
      """,
        [ownerId, materialId, documentId],
      );

  Future<void> recordPublishedCurrent(
    String materialId,
    String documentId, {
    required Future<bool> Function() authorized,
  }) => _transaction(() async {
    await _requireRemoteConsent(authorized);
    await _recordCloudCurrent(materialId, documentId);
    await _requireRemoteConsent(authorized);
  });

  /// Apply only verified current payloads, never enqueue a cloud pull.
  Future<void> selectCloudCurrent(
    String materialId,
    String documentId, {
    required Future<bool> Function() authorized,
  }) => _transaction(() async {
    await _requireRemoteConsent(authorized);
    final row = await _row(materialId, documentId: documentId);
    if (row == null || !(await _snapshot(row)).canLocate) {
      throw const LearningValidationException('regenerate', 'source');
    }
    if (!await _hasSelectedLocalEdit(materialId) &&
        (await _row(materialId))?.read<String>('document_id') != documentId) {
      await _point(materialId, documentId);
    }
    await _recordCloudCurrent(materialId, documentId);
    await _db.customStatement(
      'DELETE FROM learning_remote_pending WHERE owner_id=? AND material_id=?',
      [ownerId, materialId],
    );
    _db.notifyUpdates({const TableUpdate('learning_remote_pending')});
    await _requireRemoteConsent(authorized);
  });

  /// A missing current manifest is a deletion only when previously observed.
  /// Keep local history and never remove an unsent local selection.
  Future<void> observeCloudCurrentMissing(
    String materialId, {
    required Future<bool> Function() authorized,
    bool explicitDelete = false,
  }) => _transaction(() async {
    await _requireRemoteConsent(authorized);
    final known = await _select(
      'SELECT document_id FROM learning_cloud_current WHERE owner_id=? AND material_id=?',
      [ownerId, materialId],
    );
    final row = await _row(materialId);
    if (explicitDelete ||
        (known.isNotEmpty &&
            row != null &&
            row.read<String>('document_id') ==
                known.single.read<String>('document_id') &&
            !await _hasSelectedLocalEdit(materialId))) {
      await _db.customStatement(
        'DELETE FROM learning_current WHERE owner_id=? AND material_id=?',
        [ownerId, materialId],
      );
      _db.notifyUpdates({const TableUpdate('learning_current')});
    }
    await _db.customStatement(
      'DELETE FROM learning_cloud_current WHERE owner_id=? AND material_id=?',
      [ownerId, materialId],
    );
    await _db.customStatement(
      'DELETE FROM learning_remote_pending WHERE owner_id=? AND material_id=?',
      [ownerId, materialId],
    );
    _db.notifyUpdates({const TableUpdate('learning_remote_pending')});
    await _requireRemoteConsent(authorized);
  });

  /// Validated stored bytes, even if the current subtitle changed.
  /// Document identity is canonical; equivalent remote encodings may differ.
  Future<List<int>?> exportRevision(String materialId, String documentId) =>
      _transaction(() async {
        final row = await _row(materialId, documentId: documentId);
        if (row == null) return null;
        final bytes = utf8.encode(row.read<String>('payload_json'));
        final payload = _validator.decode(bytes);
        if (_documentId(payload) != documentId) {
          throw const LearningValidationException(
            'payloadHashMismatch',
            'document',
          );
        }
        return bytes;
      });

  @override
  Future<LearningRevision> activate(
    String materialId,
    String documentId,
  ) => _transaction(() async {
    final row = await _row(materialId, documentId: documentId);
    if (row == null) throw StateError('Unknown learning revision.');
    final snapshot = await _snapshot(row);
    if (!snapshot.canLocate) {
      throw LearningValidationException(snapshot.availability.name, 'source');
    }
    if ((await _row(materialId))?.read<String>('document_id') != documentId) {
      await _point(materialId, documentId);
      await LearningOutboxEntry.enqueue(
        db: _db,
        ownerId: ownerId,
        materialId: materialId,
        documentId: documentId,
        nowMs: _nowMs(),
        newIntent: true,
      );
    }
    return _revision((await _row(materialId))!);
  }, write: true);

  Future<LearningContentSnapshot> _snapshot(QueryRow row) async {
    final revision = _revision(row);
    final bytes = utf8.encode(row.read<String>('payload_json'));
    late final LearningJson payload;
    try {
      payload = _validator.decode(bytes);
      if (_documentId(payload) != revision.documentId) {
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
      final binding = await _binding(revision.materialId);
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

  @override
  Future<LearningContentSnapshot?> current(String materialId) =>
      _transaction(() async {
        final row = await _row(materialId);
        return row == null ? null : await _snapshot(row);
      });

  @override
  Future<LearningContentSnapshot?> revision(
    String materialId,
    String documentId,
  ) => _transaction(() async {
    final row = await _row(materialId, documentId: documentId);
    return row == null ? null : await _snapshot(row);
  });

  @override
  Future<int> pendingCount(String materialId) => _transaction(() async {
    final rows = await _select(
      'SELECT COUNT(*) AS n FROM learning_remote_pending WHERE owner_id=? AND material_id=?',
      [ownerId, materialId],
    );
    return rows.single.read<int>('n');
  });

  @override
  Future<List<LearningRevision>> history(String materialId) => _transaction(
    () async => List.unmodifiable(
      (await _select(
        '$_revisionQuery WHERE d.owner_id = ? AND d.material_id = ? '
        'ORDER BY d.imported_at_ms DESC, d.document_id',
        [ownerId, materialId],
      )).map(_revision),
    ),
  );

  @override
  Future<List<LearningRevision>> findByGenerationKey(String generationKey) =>
      _transaction(
        () async => List.unmodifiable(
          (await _select(
            '$_revisionQuery WHERE d.owner_id = ? AND d.generation_key = ? '
            'ORDER BY d.imported_at_ms DESC, d.material_id, d.document_id',
            [ownerId, generationKey],
          )).map(_revision),
        ),
      );

  @override
  Future<List<LearningJson>> items(
    String materialId, {
    LearningItemKind? kind,
    String? cefrEstimate,
    String? cueId,
  }) => _transaction(() async {
    final row = await _row(materialId);
    if (row == null) return const <LearningJson>[];
    final snapshot = await _snapshot(row);
    final document = snapshot.validated;
    if (!snapshot.canLocate || document == null) return const <LearningJson>[];
    final cueOrdinal = cueId == null
        ? null
        : document.source.cues.indexWhere((cue) => cue.id == cueId);
    if (cueOrdinal == -1) return const <LearningJson>[];
    final rows = await _select(
      '''
      SELECT i.item_id FROM learning_items i
      WHERE i.owner_id = ? AND i.material_id = ? AND i.document_id = ?
      ${kind == null ? '' : 'AND i.kind = ?'}
      ${cefrEstimate == null ? '' : 'AND i.cefr_estimate = ?'}
      ${cueOrdinal == null ? '' : 'AND EXISTS (SELECT 1 FROM learning_occurrences o WHERE o.owner_id = i.owner_id AND o.material_id = i.material_id AND o.document_id = i.document_id AND o.item_id = i.item_id AND o.cue_ordinal = ?)'}
      ORDER BY i.item_ordinal
    ''',
      [
        ownerId,
        materialId,
        snapshot.revision.documentId,
        if (kind != null) kind.name,
        ?cefrEstimate,
        if (cueOrdinal != null) cueOrdinal.toString(),
      ],
    );
    final selected = rows.map((r) => r.read<String>('item_id')).toSet();
    return List<LearningJson>.unmodifiable(
      document.items.where((item) => selected.contains(item['itemId'])),
    );
  });
}

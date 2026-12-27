import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../core/account/account_scope.dart';
import '../../../core/db/local_database.dart';
import '../../../core/sync/sqlite_sync_outbox.dart';
import '../domain/standalone_subtitle_file.dart';
import '../domain/standalone_subtitle_file_repository.dart';

final class SqliteStandaloneSubtitleFileStore
    implements StandaloneSubtitleFileRepository {
  const SqliteStandaloneSubtitleFileStore(this._scope, this._database);

  static const _maximumBytes = 2 * 1024 * 1024;
  static const _uuid = Uuid();

  final AccountScope _scope;
  final LocalDatabase _database;

  @override
  Future<StandaloneSubtitleFile?> getStandaloneSubtitleFile(String id) async {
    final row = await _database
        .customSelect(
          '''SELECT * FROM standalone_subtitle_files
             WHERE owner_id = ? AND id = ?''',
          variables: [
            Variable.withString(_scope.ownerId),
            Variable.withString(id),
          ],
        )
        .getSingleOrNull();
    return row == null ? null : _fromRow(row);
  }

  @override
  Future<List<StandaloneSubtitleFile>> listStandaloneSubtitleFiles() async {
    final rows = await _database
        .customSelect(
          '''SELECT * FROM standalone_subtitle_files WHERE owner_id = ?
         ORDER BY binding_id, relative_path''',
          variables: [Variable.withString(_scope.ownerId)],
        )
        .get();
    return rows.map(_fromRow).toList(growable: false);
  }

  @override
  Future<StandaloneSubtitleFile?> promoteLocalSourceVersion(
    String id, {
    required int minimumRevision,
    required int updatedAtMs,
  }) => _database.transaction(() async {
    final row = await _database
        .customSelect(
          '''SELECT * FROM standalone_subtitle_files
         WHERE owner_id = ? AND id = ? AND is_source = 1''',
          variables: [
            Variable.withString(_scope.ownerId),
            Variable.withString(id),
          ],
        )
        .getSingleOrNull();
    if (row == null) return null;
    final revision = max(row.read<int>('revision') + 1, minimumRevision);
    final timestamp = max(row.read<int>('updated_at_ms') + 1, updatedAtMs);
    await _database.customStatement(
      '''UPDATE standalone_subtitle_files SET revision = ?, updated_at_ms = ?
         WHERE owner_id = ? AND id = ?''',
      [revision, timestamp, _scope.ownerId, id],
    );
    await _database.customStatement(
      '''DELETE FROM sync_outbox WHERE owner_id = ?
         AND entity_type = 'standaloneSubtitle' AND entity_id = ?
         AND state IN ('queued', 'waitingForAuth', 'needsAttention')
         AND attempts = 0''',
      [_scope.ownerId, id],
    );
    final promoted = StandaloneSubtitleFile(
      ownerId: _scope.ownerId,
      id: id,
      bindingId: row.read<String>('binding_id'),
      relativePath: row.read<String>('relative_path'),
      sha256: row.read<String>('sha256'),
      revision: revision,
      createdAtMs: row.read<int>('created_at_ms'),
      updatedAtMs: timestamp,
      originalBytes: row.read<List<int>>('original_srt'),
      isSource: true,
    );
    await _enqueue(promoted);
    return promoted;
  });

  @override
  Future<StandaloneSubtitleFile> importFolderSubtitle({
    required String bindingId,
    required String relativePath,
    required List<int> bytes,
    required String sha256,
    required int nowMs,
  }) => _save(
    bindingId: bindingId,
    relativePath: relativePath,
    bytes: bytes,
    sha256: sha256,
    nowMs: nowMs,
    enqueue: true,
  );

  @override
  Future<void> saveDownloadedStandaloneSubtitle(
    StandaloneSubtitleFile file,
  ) async {
    _validate(
      file.bindingId,
      file.relativePath,
      file.originalBytes,
      file.sha256,
    );
    if (file.ownerId != _scope.ownerId) {
      throw ArgumentError.value(
        file.ownerId,
        'ownerId',
        'Account scope mismatch.',
      );
    }
    await _database.transaction(() async {
      final current = await _database
          .customSelect(
            '''SELECT id, revision, sha256, updated_at_ms, is_source FROM standalone_subtitle_files
               WHERE owner_id = ? AND binding_id = ? AND relative_path = ?''',
            variables: [
              Variable.withString(_scope.ownerId),
              Variable.withString(file.bindingId),
              Variable.withString(file.relativePath),
            ],
          )
          .getSingleOrNull();
      if (current != null) {
        if (current.read<int>('is_source') == 1) return;
        final revision = current.read<int>('revision');
        final hash = current.read<String>('sha256');
        final updatedAt = current.read<int>('updated_at_ms');
        if (_compareVersion(
              revision,
              updatedAt,
              hash,
              file.revision,
              file.updatedAtMs,
              file.sha256,
            ) >=
            0) {
          return;
        }
        await _database.customStatement(
          '''UPDATE standalone_subtitle_files SET sha256 = ?, byte_length = ?,
            original_srt = ?, revision = ?, created_at_ms = ?, updated_at_ms = ?, is_source = 0
             WHERE owner_id = ? AND id = ?''',
          [
            file.sha256,
            file.byteLength,
            file.originalBytes,
            file.revision,
            file.createdAtMs,
            file.updatedAtMs,
            _scope.ownerId,
            current.read<String>('id'),
          ],
        );
        await _database.customStatement(
          '''DELETE FROM sync_outbox WHERE owner_id = ?
             AND entity_type = 'standaloneSubtitle' AND entity_id = ?
             AND state IN ('queued', 'waitingForAuth', 'needsAttention')''',
          [_scope.ownerId, current.read<String>('id')],
        );
        return;
      }
      await _database.customStatement(
        '''INSERT INTO standalone_subtitle_files
           (owner_id, id, binding_id, relative_path, sha256, byte_length,
            original_srt, revision, created_at_ms, updated_at_ms, is_source)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0)''',
        [
          _scope.ownerId,
          file.id,
          file.bindingId,
          file.relativePath,
          file.sha256,
          file.byteLength,
          file.originalBytes,
          file.revision,
          file.createdAtMs,
          file.updatedAtMs,
        ],
      );
    });
  }

  Future<StandaloneSubtitleFile> _save({
    required String bindingId,
    required String relativePath,
    required List<int> bytes,
    required String sha256,
    required int nowMs,
    required bool enqueue,
  }) async {
    _validate(bindingId, relativePath, bytes, sha256);
    return _database.transaction(() async {
      final current = await _database
          .customSelect(
            '''SELECT * FROM standalone_subtitle_files
               WHERE owner_id = ? AND binding_id = ? AND relative_path = ?''',
            variables: [
              Variable.withString(_scope.ownerId),
              Variable.withString(bindingId),
              Variable.withString(relativePath),
            ],
          )
          .getSingleOrNull();
      if (current != null && current.read<String>('sha256') == sha256) {
        if (enqueue && current.read<int>('is_source') != 1) {
          await _database.customStatement(
            '''UPDATE standalone_subtitle_files SET is_source = 1
               WHERE owner_id = ? AND id = ?''',
            [_scope.ownerId, current.read<String>('id')],
          );
        }
        return StandaloneSubtitleFile(
          ownerId: _scope.ownerId,
          id: current.read<String>('id'),
          bindingId: bindingId,
          relativePath: relativePath,
          sha256: sha256,
          revision: current.read<int>('revision'),
          createdAtMs: current.read<int>('created_at_ms'),
          updatedAtMs: current.read<int>('updated_at_ms'),
          originalBytes: bytes,
          isSource: enqueue || current.read<int>('is_source') == 1,
        );
      }
      final id =
          current?.read<String>('id') ??
          _uuid.v5(
            Namespace.url.value,
            'elp-subtitle:${_scope.ownerId}/$bindingId/$relativePath',
          );
      final revision = (current?.read<int>('revision') ?? 0) + 1;
      final createdAtMs = current?.read<int>('created_at_ms') ?? nowMs;
      if (current != null) {
        await _database.customStatement(
          '''DELETE FROM sync_outbox WHERE owner_id = ?
             AND entity_type = 'standaloneSubtitle' AND entity_id = ?
             AND state IN ('queued', 'waitingForAuth', 'needsAttention')''',
          [_scope.ownerId, id],
        );
      }
      await _database.customStatement(
        '''INSERT INTO standalone_subtitle_files
           (owner_id, id, binding_id, relative_path, sha256, byte_length,
            original_srt, revision, created_at_ms, updated_at_ms, is_source)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
           ON CONFLICT(owner_id, id) DO UPDATE SET sha256 = excluded.sha256,
             byte_length = excluded.byte_length, original_srt = excluded.original_srt,
             revision = excluded.revision, updated_at_ms = excluded.updated_at_ms,
             is_source = MAX(standalone_subtitle_files.is_source, excluded.is_source)''',
        [
          _scope.ownerId,
          id,
          bindingId,
          relativePath,
          sha256,
          bytes.length,
          bytes,
          revision,
          createdAtMs,
          nowMs,
          enqueue ? 1 : 0,
        ],
      );
      if (enqueue) {
        await _enqueue(
          StandaloneSubtitleFile(
            ownerId: _scope.ownerId,
            id: id,
            bindingId: bindingId,
            relativePath: relativePath,
            sha256: sha256,
            revision: revision,
            createdAtMs: createdAtMs,
            updatedAtMs: nowMs,
            originalBytes: bytes,
            isSource: true,
          ),
        );
      }
      return StandaloneSubtitleFile(
        ownerId: _scope.ownerId,
        id: id,
        bindingId: bindingId,
        relativePath: relativePath,
        sha256: sha256,
        revision: revision,
        createdAtMs: createdAtMs,
        updatedAtMs: nowMs,
        originalBytes: bytes,
        isSource: enqueue,
      );
    });
  }

  StandaloneSubtitleFile _fromRow(QueryRow row) => StandaloneSubtitleFile(
    ownerId: row.read<String>('owner_id'),
    id: row.read<String>('id'),
    bindingId: row.read<String>('binding_id'),
    relativePath: row.read<String>('relative_path'),
    sha256: row.read<String>('sha256'),
    revision: row.read<int>('revision'),
    createdAtMs: row.read<int>('created_at_ms'),
    updatedAtMs: row.read<int>('updated_at_ms'),
    originalBytes: row.read<List<int>>('original_srt'),
    isSource: row.read<int>('is_source') == 1,
  );

  Future<void> _enqueue(StandaloneSubtitleFile file) =>
      SqliteSyncOutbox.enqueueStandaloneSubtitleInTransaction(
        db: _database,
        ownerId: _scope.ownerId,
        fileId: file.id,
        bindingId: file.bindingId,
        relativePath: file.relativePath,
        sha256: file.sha256,
        byteLength: file.byteLength,
        revision: file.revision,
        updatedAtMs: file.updatedAtMs,
        nowMs: file.updatedAtMs,
      );

  void _validate(
    String bindingId,
    String relativePath,
    List<int> bytes,
    String digest,
  ) {
    final parts = relativePath.split('/');
    if (bindingId.isEmpty ||
        relativePath.isEmpty ||
        relativePath.startsWith('/') ||
        parts.any((part) => part.isEmpty || part == '.' || part == '..') ||
        !relativePath.toLowerCase().endsWith('.srt') ||
        bytes.isEmpty ||
        bytes.length > _maximumBytes ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest) ||
        sha256.convert(bytes).toString() != digest) {
      throw ArgumentError('Invalid standalone SRT source.');
    }
  }

  int _compareVersion(
    int revisionA,
    int updatedAtA,
    String hashA,
    int revisionB,
    int updatedAtB,
    String hashB,
  ) {
    final byRevision = revisionA.compareTo(revisionB);
    if (byRevision != 0) return byRevision;
    final byTime = updatedAtA.compareTo(updatedAtB);
    return byTime != 0 ? byTime : hashA.compareTo(hashB);
  }
}

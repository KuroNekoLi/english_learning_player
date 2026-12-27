import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';

import '../../../core/account/account_scope.dart';
import '../../../core/db/local_database.dart';
import '../../../core/sync/subtitle_outbox_entry.dart';
import '../../learning_content/data/sqlite_learning_content_repository.dart';
import '../domain/reconciliation_sidecars.dart';
import 'sqlite_subtitle_track_store.dart';

/// Inspect and migrate only selected, unpublished sidecars. Other history
/// and learner references are checked separately by the material reconciler.
final class SqliteSidecarReconciler {
  SqliteSidecarReconciler(this.scope, this.db)
    : tracks = SqliteSubtitleTrackStore(scope, db),
      learning = SqliteLearningContentRepository(scope: scope, database: db);
  final AccountScope scope;
  final LocalDatabase db;
  final SqliteSubtitleTrackStore tracks;
  final SqliteLearningContentRepository learning;
  String get owner => scope.ownerId;

  Future<ReconciliationSidecars?> inspect(String alias, String target) async {
    final local = await tracks.listSubtitleTracks(alias);
    if (local.any(
      (t) =>
          !t.isSelected ||
          t.isDownloadedReplica ||
          !const {'en', 'zh'}.contains(reconciliationLanguage(t)),
    )) {
      return null;
    }
    if (local.map(reconciliationLanguage).toSet().length != local.length) {
      return null;
    }
    final targetTracks = (await tracks.listSubtitleTracks(target))
        .where((t) => t.isSelected)
        .toList();
    for (final a in local) {
      final b = targetTracks
          .where((t) => reconciliationLanguage(t) == reconciliationLanguage(a))
          .singleOrNull;
      if (b != null && !sameReconciliationTrack(a, b)) return null;
    }
    final history = await learning.history(alias);
    ReconciliationLearning? document;
    if (history.isNotEmpty) {
      final current = await learning.current(alias);
      if (history.length != 1 || current == null || !current.canLocate) {
        return null;
      }
      final id = current.revision.documentId;
      final bytes = await learning.exportRevision(alias, id);
      if (bytes == null) return null;
      document = (documentId: id, bytes: List.unmodifiable(bytes));
    }
    final targetLearning = await learning.current(target);
    // Never change the selected anchor set of an existing target document.
    if (targetLearning != null &&
        (local.any(
              (a) => !targetTracks.any((b) => sameReconciliationTrack(a, b)),
            ) ||
            (document != null &&
                (!targetLearning.canLocate ||
                    targetLearning.revision.documentId !=
                        document.documentId)))) {
      return null;
    }
    if (document != null) {
      if (targetTracks.any(
        (b) => !local.any((a) => sameReconciliationTrack(a, b)),
      )) {
        return null;
      }
      final pending = await db
          .customSelect(
            'SELECT 1 FROM learning_remote_pending WHERE owner_id=? AND material_id=? LIMIT 1',
            variables: [
              Variable.withString(owner),
              Variable.withString(target),
            ],
          )
          .get();
      if (pending.isNotEmpty) return null;
      final targetHistory = await learning.history(target);
      if (targetHistory.any((r) => r.documentId != document!.documentId) &&
          targetLearning == null) {
        return null;
      }
    }
    final evidence = ReconciliationSidecars(local, document);
    if (!await validJobs(alias, target, evidence)) return null;
    return evidence;
  }

  Future<bool> validJobs(
    String alias,
    String target,
    ReconciliationSidecars evidence,
  ) async {
    final rows = await db
        .customSelect(
          """SELECT entity_id,entity_type,operation,payload_json,payload_hash,state,
                first_dispatched_at_ms,attempts
         FROM sync_outbox WHERE owner_id=? AND entity_id IN (?,?)
         AND entity_type IN ('subtitle','learning') AND state!='completed'""",
          variables: [
            Variable.withString(owner),
            Variable.withString(alias),
            Variable.withString(target),
          ],
        )
        .get();
    for (final row in rows) {
      if (row.read<String>('entity_id') == target ||
          !const {
            'queued',
            'waitingForAuth',
          }.contains(row.read<String>('state')) ||
          row.readNullable<int>('first_dispatched_at_ms') != null ||
          row.read<int>('attempts') != 0) {
        return false;
      }
      final json = row.read<String>('payload_json');
      final subtitle = row.read<String>('entity_type') == 'subtitle';
      if (subtitle && evidence.tracks.isEmpty) return false;
      if (!subtitle && evidence.learning == null) return false;
      final expected = subtitle
          ? SubtitleOutboxEntry.payload(alias)
          : jsonEncode({
              'schemaVersion': 1,
              'materialId': alias,
              'documentId': evidence.learning!.documentId,
            });
      if (json != expected ||
          row.read<String>('operation') !=
              (subtitle ? 'publishSubtitles' : 'publishLearning') ||
          row.read<String>('payload_hash') !=
              sha256.convert(utf8.encode(json)).toString()) {
        return false;
      }
    }
    return true;
  }

  /// Called only in the surrounding material transaction after cloud proof.
  Future<void> migrate(
    String alias,
    String target,
    ReconciliationSidecars evidence,
    Future<bool> Function() authorized,
  ) async {
    final targetTracks = (await tracks.listSubtitleTracks(target))
        .where((t) => t.isSelected)
        .toList();
    for (final track in evidence.tracks) {
      final selected = !targetTracks.any(
        (t) => reconciliationLanguage(t) == reconciliationLanguage(track),
      );
      await db.customStatement(
        'UPDATE subtitle_tracks SET material_id=?,is_selected=? WHERE owner_id=? AND id=? AND material_id=?',
        [target, selected ? 1 : 0, owner, track.id, alias],
      );
    }
    db.notifyUpdates({const TableUpdate('subtitle_tracks')});
    if (evidence.learning case final document?) {
      final original = (await learning.history(alias)).single;
      await learning.cacheRemote(
        target,
        document.bytes,
        expectedDocumentId: document.documentId,
        selectIfEmpty: true,
        authorized: authorized,
      );
      await learning.selectCloudCurrent(
        target,
        document.documentId,
        authorized: authorized,
      );
      final current = await learning.current(target);
      if (current == null ||
          !current.canLocate ||
          current.revision.documentId != document.documentId) {
        throw StateError('Reconciled learning anchors are not current.');
      }
      await db.customStatement(
        'UPDATE learning_documents SET imported_at_ms=MIN(imported_at_ms,?) WHERE owner_id=? AND material_id=? AND document_id=?',
        [original.importedAtMs, owner, target, document.documentId],
      );
      await db.customStatement(
        'DELETE FROM learning_current WHERE owner_id=? AND material_id=?',
        [owner, alias],
      );
      // Identical verified revision and its derived indexes now exist under target.
      await db.customStatement(
        'DELETE FROM learning_documents WHERE owner_id=? AND material_id=?',
        [owner, alias],
      );
      db.notifyUpdates({
        const TableUpdate('learning_current'),
        const TableUpdate('learning_documents'),
      });
    }
    await db.customStatement(
      """UPDATE sync_outbox SET state='completed',lease_until_ms=NULL,last_error=NULL,updated_at_ms=?
         WHERE owner_id=? AND entity_id=? AND entity_type IN ('subtitle','learning') AND state!='completed'""",
      [DateTime.now().millisecondsSinceEpoch, owner, alias],
    );
  }
}

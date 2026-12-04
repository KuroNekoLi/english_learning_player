import 'package:drift/drift.dart';

import '../../../core/db/account_scope.dart';
import '../../../core/db/local_database.dart';
import '../domain/sync_state.dart';

final class LocalSyncV2State {
  const LocalSyncV2State({
    required this.epoch,
    required this.catalogRevision,
    required this.progressRevision,
    required this.wordBankRevision,
  });

  final int epoch;
  final int catalogRevision;
  final int progressRevision;
  final int wordBankRevision;

  bool matches(SyncState remote) =>
      epoch == remote.epoch &&
      catalogRevision == remote.catalogRevision &&
      progressRevision == remote.progressRevision &&
      wordBankRevision == remote.wordBankRevision;
}

/// Account and project scoped V2 high-water store.
final class SqliteSyncV2Store {
  const SqliteSyncV2Store({
    required this.database,
    required this.scope,
    required this.projectId,
  });

  final LocalDatabase database;
  final AccountScope scope;
  final String projectId;

  Future<LocalSyncV2State?> read() async {
    final row = await database
        .customSelect(
          '''
      SELECT epoch, catalog_revision, progress_revision, word_bank_revision
      FROM sync_v2_account_state
      WHERE project_id = ? AND local_uid = ? AND cloud_owner_uid = ?
      ''',
          variables: [
            Variable.withString(projectId),
            Variable.withString(scope.ownerId),
            Variable.withString(scope.cloudUid),
          ],
        )
        .getSingleOrNull();
    if (row == null) return null;
    return LocalSyncV2State(
      epoch: row.read<int>('epoch'),
      catalogRevision: row.read<int>('catalog_revision'),
      progressRevision: row.read<int>('progress_revision'),
      wordBankRevision: row.read<int>('word_bank_revision'),
    );
  }

  bool matches(LocalSyncV2State local, SyncState remote) =>
      local.matches(remote);
}

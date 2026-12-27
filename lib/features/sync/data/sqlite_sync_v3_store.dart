import 'package:drift/drift.dart';

import '../../../core/account/account_scope.dart';
import '../../../core/db/local_database.dart';
import '../domain/sync_v3.dart';

final class SqliteSyncV3Store {
  const SqliteSyncV3Store({
    required this.database,
    required this.scope,
    required this.projectId,
  });
  final LocalDatabase database;
  final AccountScope scope;
  final String projectId;
  List<String> _key(SyncV3Domain d) => [
    projectId,
    scope.ownerId,
    scope.cloudUid,
    d.name,
  ];
  Future<SyncV3Cursor?> read(SyncV3Domain d) async {
    final row = await database
        .customSelect(
          'SELECT generation,revision FROM sync_v3_domain_cursor WHERE project_id=? AND local_uid=? AND cloud_owner_uid=? AND domain=?',
          variables: _key(d).map(Variable.withString).toList(),
        )
        .getSingleOrNull();
    return row == null
        ? null
        : (
            generation: row.read<int>('generation'),
            revision: row.read<int>('revision'),
          );
  }

  Future<void> commit({
    required SyncV3Domain domain,
    required SyncV3Cursor? expected,
    required SyncV3Cursor next,
    required bool bootstrap,
    required Future<void> Function() apply,
  }) => database.transaction(() async {
    if (projectId.isEmpty ||
        next.generation < 1 ||
        next.revision < 0 ||
        (!bootstrap &&
            (expected == null ||
                expected.generation != next.generation ||
                next.revision <= expected.revision)) ||
        (expected != null &&
            (next.generation < expected.generation ||
                (next.generation == expected.generation &&
                    next.revision < expected.revision))) ||
        await read(domain) != expected) {
      gapV3();
    }
    await apply();
    await database.customStatement(
      '''
    INSERT INTO sync_v3_domain_cursor(project_id,local_uid,cloud_owner_uid,domain,generation,revision)
    VALUES(?,?,?,?,?,?) ON CONFLICT(project_id,local_uid,cloud_owner_uid,domain)
    DO UPDATE SET generation=excluded.generation,revision=excluded.revision
   ''',
      [..._key(domain), next.generation, next.revision],
    );
  });
}

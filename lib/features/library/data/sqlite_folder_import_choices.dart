import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../core/account/account_scope.dart';
import '../../../core/db/local_database.dart';
import '../domain/folder_import_choice.dart';

final class SqliteFolderImportChoices implements FolderImportChoiceRepository {
  const SqliteFolderImportChoices(this._scope, this._database);

  final AccountScope _scope;
  final LocalDatabase _database;

  @override
  Future<String> resolveBinding(String bindingId, String sourceIdentity) =>
      _database.transaction(() async {
        // Adopt the installed source catalog once. Other source roots have
        // independent catalogs even though they share a native bookmark slot.
        await _database.customStatement(
          'INSERT OR IGNORE INTO folder_import_choices VALUES (?, ?, ?, ?, ?)',
          [_scope.ownerId, bindingId, '', 'legacy-source', sourceIdentity],
        );
        final legacy = await _database
            .customSelect(
              '''SELECT selection FROM folder_import_choices
             WHERE owner_id = ? AND binding_id = ?
               AND relative_path = '' AND kind = 'legacy-source' ''',
              variables: [
                Variable.withString(_scope.ownerId),
                Variable.withString(bindingId),
              ],
            )
            .getSingle();
        if (legacy.read<String>('selection') == sourceIdentity) {
          return bindingId;
        }
        // The catalog identifier may appear in a cloud subtitle manifest.
        // Keep the native path fingerprint exclusively in this local table.
        await _database.customStatement(
          'INSERT OR IGNORE INTO folder_import_choices VALUES (?, ?, ?, ?, ?)',
          [
            _scope.ownerId,
            bindingId,
            sourceIdentity,
            'source-catalog',
            const Uuid().v4(),
          ],
        );
        final catalog = await _database
            .customSelect(
              '''SELECT selection FROM folder_import_choices
             WHERE owner_id = ? AND binding_id = ?
               AND relative_path = ? AND kind = 'source-catalog' ''',
              variables: [
                Variable.withString(_scope.ownerId),
                Variable.withString(bindingId),
                Variable.withString(sourceIdentity),
              ],
            )
            .getSingle();
        return catalog.read<String>('selection');
      });

  @override
  Future<Map<FolderImportChoiceKey, String>> choices(String bindingId) async {
    final rows = await _database
        .customSelect(
          '''SELECT relative_path, kind, selection FROM folder_import_choices
             WHERE owner_id = ? AND binding_id = ?
               AND kind NOT IN ('legacy-source', 'source-catalog') ''',
          variables: [
            Variable.withString(_scope.ownerId),
            Variable.withString(bindingId),
          ],
        )
        .get();
    return {
      for (final row in rows)
        (
          relativePath: row.read<String>('relative_path'),
          kind: row.read<String>('kind'),
        ): row.read<String>(
          'selection',
        ),
    };
  }

  @override
  Future<void> remember(
    String bindingId,
    FolderImportChoiceKey key,
    String selection,
  ) => _database.customStatement(
    '''INSERT INTO folder_import_choices VALUES (?, ?, ?, ?, ?)
       ON CONFLICT (owner_id, binding_id, relative_path, kind)
       DO UPDATE SET selection = excluded.selection''',
    [_scope.ownerId, bindingId, key.relativePath, key.kind, selection],
  );

  @override
  Future<Map<String, String>> originalMaterialTitles() async {
    final rows = await _database
        .customSelect(
          'SELECT id, title FROM materials WHERE owner_id = ?',
          variables: [Variable.withString(_scope.ownerId)],
        )
        .get();
    return {
      for (final row in rows) row.read<String>('id'): row.read<String>('title'),
    };
  }
}

import 'package:drift/drift.dart';

import '../../../core/db/account_scope.dart';
import '../../../core/db/local_database.dart';
import '../domain/learning_notes.dart';
import '../domain/personal_learning.dart';
import 'sqlite_learning_content_repository.dart';

/// Local, account-scoped learner state, independent of immutable revisions.
final class SqlitePersonalLearningRepository {
  SqlitePersonalLearningRepository({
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
  String get ownerId => _scope.ownerId;
  bool get canEdit => ownerId == _scope.cloudUid;
  void _check({bool write = false}) {
    if (!_isCurrent()) throw StateError('The selected account has changed.');
    if (write && !canEdit) throw StateError('Personal learning is read-only.');
  }

  Future<T> _transaction<T>(
    Future<T> Function() action, {
    bool write = false,
  }) async {
    _check(write: write);
    final result = await _db.transaction(() async {
      _check(write: write);
      final value = await action();
      _check(write: write);
      return value;
    });
    _check(write: write);
    return result;
  }

  Stream<void> get changes => _db
      .tableUpdates(
        const TableUpdateQuery.allOf([
          TableUpdateQuery.onTableName('learner_profiles'),
          TableUpdateQuery.onTableName('learner_items'),
        ]),
      )
      .map((_) {});
  Future<PersonalLearningSnapshot> load(String materialId) =>
      _transaction(() async {
        final p = await _db
            .customSelect(
              'SELECT cefr,recommended FROM learner_profiles WHERE owner_id=?',
              variables: [Variable.withString(ownerId)],
            )
            .getSingleOrNull();
        final rows = await _db
            .customSelect(
              'SELECT * FROM learner_items WHERE owner_id=? AND material_id=?',
              variables: [
                Variable.withString(ownerId),
                Variable.withString(materialId),
              ],
            )
            .get();
        return PersonalLearningSnapshot(
          profile: LearnerProfile(
            level: p?.readNullable<String>('cefr') == null
                ? null
                : LearnerCefr.values.byName(p!.read<String>('cefr')),
            recommended: p?.read<int>('recommended') == 1,
          ),
          entries: Map.unmodifiable({
            for (final r in rows)
              r.read<String>('item_id'): PersonalLearningEntry(
                itemId: r.read<String>('item_id'),
                category: LearningNotesCategory.values.byName(
                  r.read<String>('kind'),
                ),
                title: r.read<String>('title'),
                meaning: r.read<String>('meaning'),
                status: StudyStatus.values.byName(r.read<String>('status')),
                saved: r.read<int>('saved') == 1,
                updatedAtMs: r.read<int>('updated_at_ms'),
              ),
          }),
          canEdit: canEdit,
        );
      });
  Future<void> setProfile(LearnerProfile profile) => _transaction(() async {
    await _db.customStatement(
      '''
      INSERT INTO learner_profiles(owner_id,cefr,recommended)
      VALUES(?,?,?) ON CONFLICT(owner_id) DO UPDATE SET
      cefr=excluded.cefr,recommended=excluded.recommended
    ''',
      [ownerId, profile.level?.name, profile.recommended ? 1 : 0],
    );
    _db.notifyUpdates({const TableUpdate('learner_profiles')});
  }, write: true);

  /// Require exact selected and validated revision at transaction time. Neither
  /// stale preview nor a forged item id can mutate learner state.
  Future<void> update({
    required String materialId,
    required String documentId,
    required String itemId,
    StudyStatus? status,
    bool? saved,
  }) => _transaction(() async {
    if (status == null && saved == null) throw ArgumentError('No change');
    final content = SqliteLearningContentRepository(
      scope: _scope,
      database: _db,
      isCurrent: _isCurrent,
    );
    final snapshot = await content.current(materialId);
    if (snapshot?.canLocate != true ||
        snapshot!.revision.documentId != documentId) {
      throw StateError('The selected learning revision has changed.');
    }
    final item = snapshot.validated!.items
        .where((i) => i['itemId'] == itemId)
        .firstOrNull;
    if (item == null) throw StateError('Learning item not found.');
    final kind = item['kind'] as String;
    // Vocabulary bookmarks remain in the dictionary word bank; the learning
    // status of a vocabulary item is independent and supported here.
    if (kind == 'vocabulary' && saved != null) {
      throw StateError('Use the word bank for vocabulary.');
    }
    final row = await _db
        .customSelect(
          'SELECT status,saved FROM learner_items WHERE owner_id=? AND material_id=? AND item_id=?',
          variables: [
            Variable.withString(ownerId),
            Variable.withString(materialId),
            Variable.withString(itemId),
          ],
        )
        .getSingleOrNull();
    final nextStatus =
        status ??
        (row == null
            ? StudyStatus.unseen
            : StudyStatus.values.byName(row.read<String>('status')));
    final nextSaved = saved ?? (row?.read<int>('saved') == 1);
    if (nextStatus == StudyStatus.unseen && !nextSaved) {
      await _db.customStatement(
        'DELETE FROM learner_items WHERE owner_id=? AND material_id=? AND item_id=?',
        [ownerId, materialId, itemId],
      );
    } else {
      await _db.customStatement(
        '''
        INSERT INTO learner_items(owner_id,material_id,item_id,kind,title,meaning,status,saved,updated_at_ms)
        VALUES(?,?,?,?,?,?,?,?,?) ON CONFLICT(owner_id,material_id,item_id) DO UPDATE SET
        kind=excluded.kind,title=excluded.title,meaning=excluded.meaning,status=excluded.status,
        saved=excluded.saved,updated_at_ms=excluded.updated_at_ms
      ''',
        [
          ownerId,
          materialId,
          itemId,
          kind,
          item['displayText'],
          item['meaningZhTw'],
          nextStatus.name,
          nextSaved ? 1 : 0,
          _nowMs(),
        ],
      );
    }
    _db.notifyUpdates({const TableUpdate('learner_items')});
  }, write: true);
}

import '../../sync/data/firebase_documents.dart';

typedef WordBankSnapshotEntry = ({
  String scope,
  String id,
  Map<String, Object> record,
});

final class FirebaseWordBankSnapshot {
  const FirebaseWordBankSnapshot(this.revision, this.entries);

  final int revision;
  final List<WordBankSnapshotEntry> entries;

  static Future<FirebaseWordBankSnapshot?> fetch(
    FirebaseDocuments documents,
    String uid, {
    required int targetRevision,
    required Future<void> Function() checkConsent,
    bool requireCurrent = false,
  }) async {
    final path = ['users', uid, 'snapshots', 'wordBank'];
    await checkConsent();
    final manifest = await documents.readStructuredDocument(uid, path);
    if (manifest == null) return null;
    final revision = manifest['revision'];
    final generation = manifest['generation'];
    final count = manifest['chunkCount'];
    final total = manifest['entryCount'];
    if (manifest['schemaVersion'] != 1 ||
        manifest['ownerId'] != uid ||
        revision is! int ||
        revision < 0 ||
        generation is! String ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(generation) ||
        count is! int ||
        count < 0 ||
        count > 10000 ||
        total is! int ||
        total < 0 ||
        (count == 0) != (total == 0)) {
      throw const FormatException('Invalid word bank snapshot manifest');
    }
    if (revision > targetRevision ||
        (requireCurrent && revision != targetRevision)) {
      return null;
    }
    final entries = <WordBankSnapshotEntry>[];
    final seen = <(String, String)>{};
    for (var index = 0; index < count; index++) {
      await checkConsent();
      final chunkId = [generation, index.toString().padLeft(6, '0')].join('-');
      final chunk = await documents.readStructuredDocument(uid, [
        ...path,
        'wordBankChunks',
        chunkId,
      ]);
      if (chunk == null ||
          chunk['schemaVersion'] != 1 ||
          chunk['ownerId'] != uid ||
          chunk['revision'] != revision ||
          chunk['generation'] != generation ||
          chunk['index'] != index ||
          chunk['entries'] is! List<Object?>) {
        throw const FormatException('Invalid word bank snapshot chunk');
      }
      final values = chunk['entries']! as List<Object?>;
      if (values.isEmpty) {
        throw const FormatException('Empty word bank snapshot chunk');
      }
      for (final value in values) {
        if (value is! Map<String, Object?> ||
            value['scope'] is! String ||
            value['id'] is! String ||
            value['record'] is! Map<String, Object?>) {
          throw const FormatException('Invalid word bank snapshot entry');
        }
        final scope = value['scope']! as String;
        final id = value['id']! as String;
        final record = Map<String, Object>.from(
          value['record']! as Map<String, Object?>,
        );
        if (!const {'wordBank', 'wordContexts'}.contains(scope) ||
            id.isEmpty ||
            id.contains('/') ||
            !seen.add((scope, id)) ||
            record['ownerId'] != uid ||
            (scope == 'wordBank' ? record['word'] : record['contextId']) !=
                id) {
          throw const FormatException('Invalid word bank snapshot identity');
        }
        entries.add((scope: scope, id: id, record: record));
      }
    }
    await checkConsent();
    if (entries.length != total) {
      throw const FormatException('Incomplete word bank snapshot');
    }
    return FirebaseWordBankSnapshot(revision, List.unmodifiable(entries));
  }
}

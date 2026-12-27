import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:english_learning_player/core/account/account_scope.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/features/learning_content/data/sqlite_learning_content_repository.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_document.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_document_codec.dart';
import 'package:flutter_test/flutter_test.dart';

import 'learning_repository_test.dart' show seed, original, count, scope;

void main() {
  test('legacy formatting normalizes only after raw digest and canonical ID validation', () async {
    final db = LocalDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await seed(db, scope, 'm');
    final writer = SqliteLearningContentRepository(scope: scope, database: db);
    final rev = await writer.publish('m', original());
    final canonical = (await writer.exportRevision('m', rev.documentId))!;
    final pretty = utf8.encode(
      const JsonEncoder.withIndent('  ')
          .convert(jsonDecode(utf8.decode(canonical))),
    );
    final digest = sha256.convert(pretty).toString();
    expect(pretty, isNot(canonical));
    List<int> normalize(
      List<int> bytes, {
      String? id,
      String? hash,
      int? size,
    }) => normalizeVerifiedLearningBytes(
      bytes,
      documentId: id ?? rev.documentId,
      sha256Digest: hash ?? digest,
      byteLength: size ?? pretty.length,
    );
    expect(normalize(pretty), canonical);
    expect(
      () => normalize(pretty, hash: List.filled(64, '0').join()),
      throwsA(isA<LearningValidationException>()),
    );
    expect(
      () => normalize(pretty, size: pretty.length + 1),
      throwsA(isA<LearningValidationException>()),
    );
    expect(
      () => normalize(pretty, id: List.filled(64, '0').join()),
      throwsA(isA<LearningValidationException>()),
    );
    final reader = AccountScope('reader', cloudUid: scope.ownerId);
    await seed(db, reader, 'm');
    final repo = SqliteLearningContentRepository(scope: reader, database: db);
    // Raw noncanonical JSON still fails strict repository API.
    await expectLater(
      repo.cacheRemote(
        'm',
        pretty,
        expectedDocumentId: rev.documentId,
        selectIfEmpty: false,
        authorized: () async => true,
      ),
      throwsA(isA<LearningValidationException>()),
    );
    final before = await count(db, 'sync_outbox');
    await repo.cacheRemote(
      'm',
      normalize(pretty),
      expectedDocumentId: rev.documentId,
      selectIfEmpty: false,
      authorized: () async => true,
    );
    await repo.selectCloudCurrent(
      'm',
      rev.documentId,
      authorized: () async => true,
    );
    expect((await repo.current('m'))?.canLocate, true);
    expect(await count(db, 'sync_outbox'), before);
  });
}

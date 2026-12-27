import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:english_learning_player/core/content/content_manifest.dart';
import 'package:english_learning_player/core/account/account_scope.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/features/dictionary/data/sqlite_content_index_store.dart';
import 'package:english_learning_player/features/dictionary/domain/word_occurrence.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:crypto/crypto.dart';

void main() {
  test('CodePilot TypeScript fixture round trips into SQLite', () async {
    final bundle = jsonDecode(
      File('test/fixtures/content-vnext/publisher-candidate.json')
          .readAsStringSync(),
    ) as Map<String, dynamic>;
    final manifest = ContentManifest.fromJson(bundle['manifestJson'] as String);
    expect(manifest.canonicalJson, bundle['manifestJson']);
    expect(manifest.digest, bundle['manifestSha256']);
    final indexJson = bundle['indexJson'] as String;
    expect(
      sha256.convert(utf8.encode(indexJson)).toString(),
      bundle['indexSha256'],
    );
    final index = jsonDecode(indexJson) as Map<String, dynamic>;
    final postings = (index['postings'] as List).map(
      (p) => WordOccurrence(
        lemma: p['lemma'] as String,
        content: manifest.content,
        transcriptSha256: index['transcriptSha256'] as String,
        segmentId: p['segmentId'] as String,
        startMs: p['startMs'] as int,
        endMs: p['endMs'] as int,
      ),
    );
    final db = LocalDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = SqliteContentIndexStore(
      db,
      AccountScope('alice'),
      projectId: 'demo',
    );
    await store.applyRelease(
      manifest,
      expectedGeneration: 0,
      generation: 1,
      occurrences: postings,
    );
    expect(await store.lookup('inflation', platformGrants: {}), isEmpty);
    final grants = {manifest.content};
    expect((await store.lookup('inflation', platformGrants: grants)).length, 1);
    expect((await store.lookup('increase', platformGrants: grants)).length, 2);
    expect(await store.lookup('abc', platformGrants: grants), isEmpty);
  });
}

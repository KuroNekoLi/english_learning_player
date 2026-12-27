import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:english_learning_player/core/content/content_manifest.dart';
import 'package:english_learning_player/core/content/content_ref.dart';
import 'package:english_learning_player/core/account/account_scope.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/features/dictionary/data/sqlite_content_index_store.dart';
import 'package:english_learning_player/features/dictionary/domain/word_occurrence.dart';
import 'package:flutter_test/flutter_test.dart';

final digest = 'a' * 64;
ContentRef shared([String release = 'r1']) =>
    ContentRef.platform(materialId: 'lesson', releaseId: release);
ContentRef personal(String uid) =>
    ContentRef.private(ownerId: uid, materialId: 'lesson', releaseId: 'r1');
ContentManifest manifest(
  ContentRef ref, {
  String title = 'Lesson',
  bool summary = false,
}) => ContentManifest(
  content: ref,
  title: title,
  artifacts: [
    ContentArtifact(
      slot: 'transcript-en',
      kind: 'transcript',
      sha256: digest,
      byteLength: 50,
      mediaType: 'text/plain',
      schemaVersion: 1,
    ),
    if (summary)
      ContentArtifact(
        slot: 'summary-en',
        kind: 'summary',
        sha256: 'b' * 64,
        byteLength: 100,
        mediaType: 'application/json',
        schemaVersion: 1,
      ),
  ],
);
WordOccurrence occurrence(
  ContentRef ref, {
  String cue = 's1',
  String word = 'inflation',
  String? source,
}) => WordOccurrence(
  lemma: word,
  content: ref,
  transcriptSha256: source ?? digest,
  segmentId: cue,
  startMs: 100,
  endMs: 200,
);

void main() {
  // Tests intentionally use separate in-memory and on-disk executors.
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late LocalDatabase db;
  late SqliteContentIndexStore alice, bob;
  setUp(() {
    db = LocalDatabase(NativeDatabase.memory());
    alice = SqliteContentIndexStore(
      db,
      AccountScope('alice'),
      projectId: 'demo',
    );
    bob = SqliteContentIndexStore(db, AccountScope('bob'), projectId: 'demo');
  });
  tearDown(() => db.close());

  test('current manifest obeys release grants and concurrent CAS', () async {
    final a = shared(), b = shared('r2'), c = shared('r3');
    await alice.applyRelease(
      manifest(a),
      expectedGeneration: 0,
      generation: 1,
      occurrences: [occurrence(a)],
    );
    expect(await alice.readCurrent(a, platformGrants: {}), isNull);
    expect(
      (await alice.readCurrent(a, platformGrants: {a}))!.digest,
      manifest(a).digest,
    );
    Future<bool> attempt(ContentRef ref) async {
      try {
        await alice.applyRelease(
          manifest(ref),
          expectedGeneration: 1,
          generation: 2,
          occurrences: [occurrence(ref)],
        );
        return true;
      } on StateError {
        return false;
      }
    }

    final results = await Future.wait([attempt(b), attempt(c)]);
    expect(results.where((v) => v).length, 1);
    final winner = results.first ? b : c;
    expect(await alice.readCurrent(a, platformGrants: {a}), isNull);
    expect(
      (await alice.readCurrent(winner, platformGrants: {winner}))!.content,
      winner,
    );
    expect(
      (await alice.lookup(
        'inflation',
        platformGrants: {a, b, c},
      )).single.content,
      winner,
    );
  });

  test('manifest is canonical and extensible without changing schema', () {
    final a = manifest(shared(), summary: true);
    final b = ContentManifest(
      content: a.content,
      title: a.title,
      artifacts: a.artifacts.reversed,
    );
    expect(a.digest, b.digest);
    expect(ContentManifest.fromJson(a.canonicalJson).digest, a.digest);
    expect(a.artifacts.map((a) => a.kind), contains('summary'));
    expect(
      () => ContentManifest(
        content: a.content,
        title: a.title,
        artifacts: [a.artifacts.first, a.artifacts.first],
      ),
      throwsFormatException,
    );
  });
  test(
    'account/project isolation and release-specific platform grants',
    () async {
      final platform = shared(), a = personal('alice'), b = personal('bob');
      for (final store in [alice, bob]) {
        await store.applyRelease(
          manifest(platform),
          expectedGeneration: 0,
          generation: 1,
          occurrences: [occurrence(platform)],
        );
      }
      await alice.applyRelease(
        manifest(a),
        expectedGeneration: 0,
        generation: 1,
        occurrences: [occurrence(a)],
      );
      await bob.applyRelease(
        manifest(b),
        expectedGeneration: 0,
        generation: 1,
        occurrences: [occurrence(b)],
      );
      expect(
        (await alice.lookup(
          'inflation',
          platformGrants: {platform},
        )).map((p) => p.content),
        unorderedEquals([platform, a]),
      );
      expect(
        (await bob.lookup('inflation', platformGrants: {})).single.content,
        b,
      );
      await expectLater(
        bob.applyRelease(
          manifest(a),
          expectedGeneration: 0,
          generation: 1,
          occurrences: [occurrence(a)],
        ),
        throwsStateError,
      );
      final other = SqliteContentIndexStore(
        db,
        AccountScope('alice'),
        projectId: 'other',
      );
      expect(
        await other.lookup('inflation', platformGrants: {platform}),
        isEmpty,
      );
      final reader = SqliteContentIndexStore(
        db,
        AccountScope('reader', cloudUid: 'alice'),
        projectId: 'demo',
      );
      expect(
        await reader.lookup('inflation', platformGrants: {platform}),
        isEmpty,
      );
    },
  );
  test(
    'CAS, replay, immutable releases, stale rebuild and tombstone',
    () async {
      final a = shared(), b = shared('r2');
      final m = manifest(a);
      await alice.applyRelease(
        m,
        expectedGeneration: 0,
        generation: 1,
        occurrences: [occurrence(a)],
      );
      await alice.applyRelease(
        m,
        expectedGeneration: 0,
        generation: 1,
        occurrences: [occurrence(a)],
      );
      await expectLater(
        alice.applyRelease(
          manifest(a, title: 'mutated'),
          expectedGeneration: 1,
          generation: 2,
          occurrences: [occurrence(a)],
        ),
        throwsStateError,
      );
      final next = manifest(b, summary: true);
      await alice.applyRelease(
        next,
        expectedGeneration: 1,
        generation: 2,
        occurrences: [occurrence(b, word: 'economy')],
      );
      expect(await alice.lookup('inflation', platformGrants: {a, b}), isEmpty);
      expect(
        (await alice.lookup('economy', platformGrants: {b})).single.content,
        b,
      );
      await expectLater(
        alice.rebuild(m, generation: 1, occurrences: [occurrence(a)]),
        throwsStateError,
      );
      await alice.rebuild(
        next,
        generation: 2,
        occurrences: [occurrence(b, cue: 's2', word: 'economy')],
      );
      expect(
        (await alice.lookup('economy', platformGrants: {b})).single.segmentId,
        's2',
      );
      await alice.remove(b, expectedGeneration: 2, generation: 3);
      await alice.remove(b, expectedGeneration: 2, generation: 3);
      expect(await alice.head(b), (generation: 3, releaseId: null));
      expect(await alice.lookup('economy', platformGrants: {b}), isEmpty);
      await expectLater(
        alice.applyRelease(
          next,
          expectedGeneration: 1,
          generation: 2,
          occurrences: [occurrence(b)],
        ),
        throwsStateError,
      );
    },
  );
  test(
    'rollback after insertion failure preserves previous release and postings',
    () async {
      final a = shared(), b = shared('r2');
      await alice.applyRelease(
        manifest(a),
        expectedGeneration: 0,
        generation: 1,
        occurrences: [occurrence(a)],
      );
      await db.customStatement("""
      CREATE TRIGGER fixture_fail_posting BEFORE INSERT ON content_cache_occurrences
      WHEN NEW.segment_id='fail' BEGIN SELECT RAISE(ABORT,'injected'); END
    """);
      await expectLater(
        alice.applyRelease(
          manifest(b),
          expectedGeneration: 1,
          generation: 2,
          occurrences: [occurrence(b, cue: 'fail')],
        ),
        throwsA(anything),
      );
      expect(await alice.head(a), (generation: 1, releaseId: 'r1'));
      expect(
        (await alice.lookup(
          'inflation',
          platformGrants: {a, b},
        )).single.content,
        a,
      );
      final row = await db
          .customSelect(
            "SELECT COUNT(*) AS n FROM content_cache_releases WHERE release_id='r2'",
          )
          .getSingle();
      expect(row.read<int>('n'), 0);
      await expectLater(
        alice.applyRelease(
          manifest(b),
          expectedGeneration: 1,
          generation: 2,
          occurrences: [occurrence(b, source: 'c' * 64)],
        ),
        throwsFormatException,
      );
    },
  );
  test('bounded keyset pages, duplicate postings, source grants', () async {
    final a = shared();
    await alice.applyRelease(
      manifest(a),
      expectedGeneration: 0,
      generation: 1,
      occurrences: [
        for (final cue in ['s1', 's2', 's3', 's3']) occurrence(a, cue: cue),
      ],
    );
    final page = await alice.lookup('inflation', platformGrants: {a}, limit: 2);
    expect(page.map((p) => p.segmentId), ['s1', 's2']);
    final rest = await alice.lookup(
      'inflation',
      platformGrants: {a},
      limit: 2,
      after: page.last,
    );
    expect(rest.single.segmentId, 's3');
    expect(
      await alice.lookup('inflation', platformGrants: {shared('r2')}),
      isEmpty,
    );
    await expectLater(
      alice.lookup('inflation', platformGrants: {a}, limit: 101),
      throwsArgumentError,
    );
  });
  test(
    'additive v32 migration preserves existing rows and survives reopen',
    () async {
      final dir = await Directory.systemTemp.createTemp('elp-content-fixture-');
      final file = File('${dir.path}/cache.sqlite');
      LocalDatabase? disk;
      try {
        disk = LocalDatabase(NativeDatabase(file));
        await disk.customStatement(
          "INSERT INTO dictionary_saved_words(word,payload_json,saved_at_ms,pending,op_id) VALUES('fixture','{}',1,1,'old')",
        );
        for (final table in [
          'content_cache_occurrences',
          'content_cache_heads',
          'content_cache_releases',
        ]) {
          await disk.customStatement('DROP TABLE $table');
        }
        await disk.customStatement('PRAGMA user_version=32');
        await disk.close();
        disk = LocalDatabase(NativeDatabase(file));
        final row = await disk
            .customSelect(
              "SELECT pending,op_id FROM dictionary_saved_words WHERE word='fixture'",
            )
            .getSingle();
        expect(row.read<int>('pending'), 1);
        expect(row.read<String>('op_id'), 'old');
        final a = personal('alice');
        final store = SqliteContentIndexStore(
          disk,
          AccountScope('alice'),
          projectId: 'demo',
        );
        await store.applyRelease(
          manifest(a),
          expectedGeneration: 0,
          generation: 1,
          occurrences: [occurrence(a)],
        );
        await disk.close();
        disk = LocalDatabase(NativeDatabase(file));
        final reopened = SqliteContentIndexStore(
          disk,
          AccountScope('alice'),
          projectId: 'demo',
        );
        expect(
          (await reopened.lookup(
            'inflation',
            platformGrants: {},
          )).single.content,
          a,
        );
      } finally {
        await disk?.close();
        await dir.delete(recursive: true);
      }
    },
  );
}

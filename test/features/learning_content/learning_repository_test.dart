import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:english_learning_player/core/db/account_database_providers.dart';
import 'package:english_learning_player/core/account/account_scope_providers.dart';
import 'package:english_learning_player/features/learning_content/learning_content_dependencies.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/features/learning_content/data/sqlite_learning_content_repository.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_document.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_content_repository.dart';
import 'package:english_learning_player/features/library/data/sqlite_subtitle_track_store.dart';
import 'package:english_learning_player/features/subtitles/domain/bilingual_subtitle_splitter.dart';
import 'package:english_learning_player/features/subtitles/domain/srt_parser.dart';
import 'package:english_learning_player/features/subtitles/domain/subtitle_models.dart';
import 'package:flutter_test/flutter_test.dart';

const fixture = 'test/fixtures/learning_content/synthetic';
final scope = AccountScope('owner-a');

Future<void> seed(
  LocalDatabase db,
  AccountScope owner,
  String material, {
  String? content,
  int offset = 0,
}) async {
  await db.customStatement(
    '''
    INSERT OR IGNORE INTO media_assets
    (owner_id,id,sha256,byte_length,media_type,relative_path,created_at_ms)
    VALUES (?,?,?,10,'audio/mpeg','media/example.mp3',1)
  ''',
    [owner.ownerId, 'asset-$material', 'hash-$material'],
  );
  await db.customStatement(
    '''
    INSERT OR IGNORE INTO materials
    (owner_id,id,audio_asset_id,title,status,created_at_ms)
    VALUES (?,?,?,'Synthetic','localReady',1)
  ''',
    [owner.ownerId, material, 'asset-$material'],
  );
  await db.customStatement(
    'INSERT OR IGNORE INTO material_sources(owner_id,source_key,asset_id,material_id) VALUES (?,?,?,?)',
    [owner.ownerId, 'source-$material', 'asset-$material', material],
  );
  final bytes = utf8.encode(content ?? File('$fixture.srt').readAsStringSync());
  final cues = const SrtParser().parse(bytes).cues;
  final pair = const BilingualSubtitleSplitter().split(cues)!;
  final store = SqliteSubtitleTrackStore(owner, db);
  for (final (language, trackCues) in [
    ('en', pair.english),
    ('zh-TW', pair.chinese),
  ]) {
    await store.saveSubtitleTrack(
      SubtitleTrack(
        id: '$material-$language',
        ownerId: owner.ownerId,
        materialId: material,
        languageTag: language,
        sourceName: 'synthetic.srt',
        originalBytes: bytes,
        revision: 1,
        offsetMs: offset,
        selectionMode: SubtitleSelectionMode.manual,
        isSelected: true,
        cues: trackCues,
      ),
      manual: true,
      queueForPublication: false,
    );
  }
}

List<int> original() => File('$fixture.learning.json').readAsBytesSync();
List<int> revised() {
  final json = jsonDecode(utf8.decode(original())) as LearningJson;
  (json['generation'] as LearningJson)['generatedAt'] = '2026-12-01T01:00:00Z';
  return utf8.encode(jsonEncode(json));
}

Future<int> count(LocalDatabase db, String table) async =>
    (await db.customSelect('SELECT COUNT(*) AS n FROM $table').getSingle())
        .read<int>('n');

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late LocalDatabase db;
  late SqliteLearningContentRepository repo;
  setUp(() async {
    db = LocalDatabase(NativeDatabase.memory());
    repo = SqliteLearningContentRepository(
      scope: scope,
      database: db,
      nowMs: () => 100,
    );
    await seed(db, scope, 'm');
  });
  tearDown(() async {
    await db.close();
  });

  test('T-LC-03 concurrent duplicate publish is serialized', () async {
    final results = await Future.wait([
      repo.publish('m', original()),
      repo.publish('m', original()),
      repo.publish('m', original()),
    ]);
    expect(results.map((r) => r.documentId).toSet(), hasLength(1));
    expect(await count(db, 'learning_documents'), 1);
    expect(await count(db, 'learning_items'), 4);
  });

  test(
    'T-LC-03 Riverpod invalidates old repository on account switch',
    () async {
      final other = AccountScope('owner-b');
      await seed(db, other, 'm');
      final container = ProviderContainer.test(
        overrides: [
          accountScopeProvider.overrideWith((ref) => ref.watch(_scopeProvider)),
          localDatabaseProvider.overrideWith((ref) async => db),
        ],
      );
      final subscription = container.listen(
        learningContentRepositoryProvider,
        (_, _) {},
      );
      addTearDown(subscription.close);
      final old = await container.read(
        learningContentRepositoryProvider.future,
      );
      await old.publish('m', original());
      container.read(_scopeProvider.notifier).switchTo(other);
      final current = await container.read(
        learningContentRepositoryProvider.future,
      );
      expect(current.ownerId, other.ownerId);
      expect(await current.current('m'), isNull);
      await expectLater(old.current('m'), throwsStateError);
      await expectLater(old.publish('m', revised()), throwsStateError);
      await current.publish('m', original());
      expect(await count(db, 'learning_documents'), 2);
    },
  );

  test('T-LC-03 publish creates atomic indexes and reads offline', () async {
    expect(await repo.current('m'), isNull);
    final revision = await repo.publish('m', original());
    expect(revision.isSelected, isTrue);
    expect(await count(db, 'learning_documents'), 1);
    expect(await count(db, 'learning_current'), 1);
    expect(await count(db, 'learning_items'), 4);
    expect(await count(db, 'learning_occurrences'), greaterThan(4));
    final current = (await repo.current('m'))!;
    expect(current.canLocate, isTrue);
    expect(current.englishTrackId, 'm-en');
    expect(current.englishTrackRevision, 1);
    final items = await repo.items(
      'm',
      kind: LearningItemKind.expression,
      cefrEstimate: 'B2',
    );
    expect(items.single['displayText'], 'come under fire');
    final occurrence =
        (items.single['occurrences'] as List).first as LearningJson;
    expect(current.playbackRange(occurrence), (startMs: 1000, endMs: 6000));
    expect(
      current.playbackRange({...occurrence, 'matchedText': 'wrong'}),
      isNull,
    );
    final cue = current.validated!.source.cues.first.id;
    expect(
      (await repo.items(
        'm',
        cueId: cue,
        kind: LearningItemKind.expression,
      )).length,
      1,
    );
    expect(await repo.items('m', cueId: 'unknown'), isEmpty);
    expect(await repo.items('m', cefrEstimate: 'A1'), isEmpty);
    expect(await db.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
  });

  test(
    'T-LC-03 identical payload is idempotent; key order does not matter',
    () async {
      final a = await repo.publish('m', original());
      final payload = jsonDecode(utf8.decode(original())) as LearningJson;
      final reordered = {
        for (final key in payload.keys.toList().reversed) key: payload[key],
      };
      final b = await repo.publish('m', utf8.encode(jsonEncode(reordered)));
      expect(a.documentId, b.documentId);
      expect(await count(db, 'learning_documents'), 1);
      expect(await count(db, 'learning_items'), 4);
    },
  );

  test(
    'T-LC-03 immutable history, explicit activation, no implicit rollback',
    () async {
      final a = await repo.publish('m', original());
      final b = await repo.publish('m', revised());
      expect(a.documentId, isNot(b.documentId));
      expect(a.generationKey, b.generationKey);
      final duplicate = await repo.publish('m', original());
      expect(duplicate.isSelected, isFalse);
      expect((await repo.current('m'))!.revision.documentId, b.documentId);
      expect((await repo.history('m')).length, 2);
      expect((await repo.revision('m', a.documentId))!.canLocate, isTrue);
      expect((await repo.activate('m', a.documentId)).isSelected, isTrue);
      expect((await repo.current('m'))!.revision.documentId, a.documentId);
      expect(await repo.revision('m', 'not-found'), isNull);
    },
  );

  test(
    'T-LC-03 malformed and wrong-source import never replaces current',
    () async {
      final a = await repo.publish('m', original());
      await expectLater(
        repo.publish('m', utf8.encode('{}')),
        throwsA(isA<LearningValidationException>()),
      );
      await seed(
        db,
        scope,
        'wrong',
        content: File('$fixture.srt')
            .readAsStringSync()
            .replaceAll('under fire', 'under pressure'),
      );
      await expectLater(
        repo.publish('wrong', original()),
        throwsA(isA<LearningValidationException>()),
      );
      await expectLater(
        repo.publish('not-found', original()),
        throwsA(isA<LearningValidationException>()),
      );
      expect((await repo.current('m'))!.revision.documentId, a.documentId);
      expect(await count(db, 'learning_documents'), 1);
    },
  );

  test(
    'T-LC-03 SQL failure rolls back new version and current pointer',
    () async {
      final a = await repo.publish('m', original());
      await db.customStatement("""
      CREATE TRIGGER reject_learning_item BEFORE INSERT ON learning_items
      BEGIN SELECT RAISE(ABORT,'synthetic failure'); END
    """);
      await expectLater(repo.publish('m', revised()), throwsA(anything));
      expect(await count(db, 'learning_documents'), 1);
      expect(await count(db, 'learning_items'), 4);
      expect((await repo.current('m'))!.revision.documentId, a.documentId);
    },
  );

  test('T-LC-03 subtitle change keeps stale payload and blocks locating/activation', () async {
    final a = await repo.publish('m', original());
    await db.customStatement(
      "UPDATE subtitle_cues SET text = 'under pressure today. We agree.' WHERE owner_id = 'owner-a' AND track_id = 'm-en' AND ordinal = 1",
    );
    final stale = (await repo.current('m'))!;
    expect(stale.availability, LearningAvailability.regenerate);
    expect(stale.payload, isNotNull);
    expect(stale.validated, isNull);
    expect(stale.canLocate, isFalse);
    expect(await repo.items('m'), isEmpty);
    await expectLater(
      repo.activate('m', a.documentId),
      throwsA(isA<LearningValidationException>()),
    );
    expect((await repo.history('m')).single.documentId, a.documentId);
  });

  test(
    'T-LC-03 offset change does not stale; timing change requires realign',
    () async {
      await repo.publish('m', original());
      await db.customStatement(
        "UPDATE subtitle_tracks SET offset_ms=250 WHERE owner_id='owner-a' AND id='m-en'",
      );
      final current = (await repo.current('m'))!;
      expect(current.canLocate, isTrue);
      final occurrence =
          (current.validated!.items.first['occurrences'] as List).first
              as LearningJson;
      expect(current.playbackRange(occurrence), (startMs: 1250, endMs: 6250));
      await db.customStatement(
        "UPDATE subtitle_cues SET end_ms=end_ms+100 WHERE owner_id='owner-a' AND track_id='m-en' AND ordinal=1",
      );
      expect(
        (await repo.current('m'))!.availability,
        LearningAvailability.realign,
      );
    },
  );

  test('T-LC-03 translation change or missing track blocks locating, preserves history', () async {
    await repo.publish('m', original());
    await db.customStatement(
      "UPDATE subtitle_cues SET text='修改翻譯' WHERE owner_id='owner-a' AND track_id='m-zh-TW' AND ordinal=1",
    );
    expect(
      (await repo.current('m'))!.availability,
      LearningAvailability.translationChanged,
    );
    await db.customStatement(
      "UPDATE subtitle_tracks SET is_selected=0 WHERE owner_id='owner-a' AND id='m-en'",
    );
    final absent = (await repo.current('m'))!;
    expect(absent.availability, LearningAvailability.missingSubtitle);
    expect(absent.payload, isNotNull);
    expect(await repo.items('m'), isEmpty);
  });

  test(
    'T-LC-03 corrupted payload is not readable or accepted as a duplicate',
    () async {
      await repo.publish('m', original());
      await db.customStatement(
        "UPDATE learning_documents SET payload_json='{}'",
      );
      final current = (await repo.current('m'))!;
      expect(current.availability, LearningAvailability.invalid);
      expect(current.payload, isNull);
      expect(await repo.items('m'), isEmpty);
      await expectLater(
        repo.publish('m', original()),
        throwsA(isA<LearningValidationException>()),
      );
    },
  );

  test(
    'T-LC-03 same generation key does not merge materials or owners',
    () async {
      final a = await repo.publish('m', original());
      await seed(db, scope, 'another');
      final b = await repo.publish('another', original());
      expect(a.documentId, b.documentId);
      expect((await repo.findByGenerationKey(a.generationKey)).length, 2);
      final other = AccountScope('owner-b');
      await seed(db, other, 'm');
      final otherRepo = SqliteLearningContentRepository(
        scope: other,
        database: db,
      );
      expect(await otherRepo.current('m'), isNull);
      expect(await otherRepo.history('m'), isEmpty);
      expect(await otherRepo.findByGenerationKey(a.generationKey), isEmpty);
      await otherRepo.publish('m', original());
      expect((await otherRepo.findByGenerationKey(a.generationKey)).length, 1);
      expect((await repo.findByGenerationKey(a.generationKey)).length, 2);
    },
  );

  test(
    'T-LC-03 reader cannot publish or activate, existing local data readable',
    () async {
      final a = await repo.publish('m', original());
      final reader = SqliteLearningContentRepository(
        scope: AccountScope(scope.ownerId, cloudUid: 'remote-owner'),
        database: db,
      );
      expect((await reader.current('m'))!.canLocate, isTrue);
      await expectLater(reader.publish('m', revised()), throwsStateError);
      await expectLater(reader.activate('m', a.documentId), throwsStateError);
      expect(await count(db, 'learning_documents'), 1);
    },
  );

  test(
    'T-LC-03 account switch during write rolls back entire transaction',
    () async {
      var current = true;
      final guarded = SqliteLearningContentRepository(
        scope: scope,
        database: db,
        isCurrent: () => current,
        nowMs: () {
          current = false;
          return 10;
        },
      );
      await expectLater(guarded.publish('m', original()), throwsStateError);
      expect(await count(db, 'learning_documents'), 0);
      expect(await count(db, 'learning_items'), 0);
      expect(await count(db, 'learning_current'), 0);
      await expectLater(guarded.current('m'), throwsStateError);
    },
  );

  test(
    'T-LC-03 source inventory disappears without deleting learning data',
    () async {
      await repo.publish('m', original());
      expect(await count(db, 'material_sources'), 1);
      // No learning table refers to a folder binding or source-file row.
      await db.customStatement(
        'DELETE FROM material_sources WHERE owner_id = ?',
        [scope.ownerId],
      );
      expect((await repo.current('m'))!.canLocate, isTrue);
    },
  );

  test('T-LC-03 v18 to current migration preserves existing rows and survives reopen', () async {
    final directory = await Directory.systemTemp.createTemp(
      'elp-learning-migration-',
    );
    final file = File('${directory.path}/library.sqlite');
    var disk = LocalDatabase(NativeDatabase(file));
    addTearDown(() async {
      await disk.close();
      await directory.delete(recursive: true);
    });
    await seed(disk, scope, 'disk');
    await disk.customStatement("""
      INSERT INTO bookmarks(owner_id,id,material_id,track_id,track_revision,language_tag,cue_id,cue_text,start_ms,end_ms,created_at_ms)
      VALUES('owner-a','bookmark','disk','disk-en',1,'en','cue-0-en','Dr. Lee will come',1000,3000,1)
    """);
    // Simulate the v18 schema by removing the five new learning tables.
    for (final table in [
      'learning_remote_pending',
      'learning_occurrences',
      'learning_items',
      'learning_current',
      'learning_documents',
    ]) {
      await disk.customStatement('DROP TABLE $table');
    }
    await disk.customStatement('PRAGMA user_version=18');
    await disk.close();
    disk = LocalDatabase(NativeDatabase(file));
    final migrated = SqliteLearningContentRepository(
      scope: scope,
      database: disk,
    );
    expect(await count(disk, 'materials'), 1);
    expect(await count(disk, 'bookmarks'), 1);
    expect(await count(disk, 'subtitle_cues'), 4);
    expect(await count(disk, 'learning_documents'), 0);
    expect(
      (await disk.customSelect('PRAGMA user_version').getSingle()).read<int>(
        'user_version',
      ),
      disk.schemaVersion,
    );
    final revision = await migrated.publish('disk', original());
    await disk.close();
    disk = LocalDatabase(NativeDatabase(file));
    final reopened = SqliteLearningContentRepository(
      scope: scope,
      database: disk,
    );
    expect(
      (await reopened.current('disk'))!.revision.documentId,
      revision.documentId,
    );
    expect((await reopened.items('disk')).length, 4);
    expect(await disk.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
  });
}

final _scopeProvider = NotifierProvider<_Scope, AccountScope>(_Scope.new);

final class _Scope extends Notifier<AccountScope> {
  @override
  AccountScope build() => scope;
  void switchTo(AccountScope value) => state = value;
}

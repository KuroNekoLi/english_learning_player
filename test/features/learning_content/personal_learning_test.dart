import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:english_learning_player/core/db/account_database_providers.dart';
import 'package:english_learning_player/core/account/account_scope_providers.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/features/learning_content/data/sqlite_learning_content_repository.dart';
import 'package:english_learning_player/features/learning_content/data/sqlite_personal_learning_repository.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_document.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_notes.dart';
import 'package:english_learning_player/features/learning_content/domain/personal_learning.dart';
import 'package:english_learning_player/features/learning_content/personal_learning_view_model.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'learning_repository_test.dart' show seed, original, revised, count;

final owner = AccountScope('owner-a');
final other = AccountScope('owner-b');

LearningNote note(String id, String? cefr) => LearningNote(
  id: id,
  category: LearningNotesCategory.expression,
  displayText: id,
  meaning: 'meaning',
  explanation: 'test',
  subtype: 'idiom',
  contexts: const [],
  examples: const [],
  cefr: cefr,
);
PersonalLearningEntry entry(
  String id,
  StudyStatus status, {
  bool saved = false,
}) => PersonalLearningEntry(
  itemId: id,
  category: LearningNotesCategory.expression,
  title: id,
  meaning: 'meaning',
  status: status,
  saved: saved,
  updatedAtMs: 1,
);

void main() {
  test(
    'T-LC-09 ranking is stable, review first, mastered last, no item hidden',
    () {
      final source = [
        note('unknown', null),
        note('mastered', 'B1'),
        note('easy', 'A2'),
        note('hard', 'B2'),
        note('same', 'B1'),
        note('review', 'C2'),
        note('tie', 'B1'),
      ];
      final state = PersonalLearningSnapshot(
        profile: const LearnerProfile(level: LearnerCefr.b1, recommended: true),
        entries: {
          'review': entry('review', StudyStatus.review, saved: true),
          'mastered': entry('mastered', StudyStatus.mastered),
        },
      );
      expect(state.order(source).map((n) => n.id), [
        'review',
        'same',
        'tie',
        'hard',
        'easy',
        'unknown',
        'mastered',
      ]);
      expect(state.matches(source[5], StudyFilter.saved), isTrue);
      expect(state.matches(source[5], StudyFilter.review), isTrue);
      expect(state.matches(source[0], StudyFilter.unseen), isTrue);
      expect(const PersonalLearningSnapshot().order(source), source);
    },
  );
  test('T-LC-09 unlocated retains exact identities, not title similarity', () {
    final state = PersonalLearningSnapshot(
      entries: {'old': entry('old', StudyStatus.mastered, saved: true)},
    );
    expect(state.unlocated([note('new', 'B1')]).single.itemId, 'old');
    expect(state.unlocated([note('old', 'B2')]), isEmpty);
  });
  group('T-LC-09 SQLite', () {
    late LocalDatabase db;
    late SqliteLearningContentRepository content;
    late SqlitePersonalLearningRepository personal;
    late String document, phrase, word;
    setUp(() async {
      db = LocalDatabase(NativeDatabase.memory());
      await seed(db, owner, 'm');
      content = SqliteLearningContentRepository(scope: owner, database: db);
      personal = SqlitePersonalLearningRepository(
        scope: owner,
        database: db,
        nowMs: () => 123,
      );
      document = (await content.publish('m', original())).documentId;
      final items = (await content.current('m'))!.validated!.items;
      phrase =
          items.singleWhere((i) => i['kind'] == 'expression')['itemId']
              as String;
      word =
          items.singleWhere((i) => i['kind'] == 'vocabulary')['itemId']
              as String;
    });
    tearDown(() => db.close());
    test('profile per owner, status and save independent, no mutation of generated document', () async {
      expect((await personal.load('m')).profile.level, isNull);
      await personal.setProfile(
        const LearnerProfile(level: LearnerCefr.b1, recommended: true),
      );
      await Future.wait([
        personal.update(
          materialId: 'm',
          documentId: document,
          itemId: phrase,
          status: StudyStatus.review,
        ),
        personal.update(
          materialId: 'm',
          documentId: document,
          itemId: phrase,
          saved: true,
        ),
      ]);
      final state = await personal.load('m');
      expect(state.profile.level, LearnerCefr.b1);
      expect(state.profile.recommended, isTrue);
      expect(state.statusOf(phrase), StudyStatus.review);
      expect(state.saved(phrase), isTrue);
      expect(state.entries[phrase]!.updatedAtMs, 123);
      expect((await content.current('m'))!.revision.documentId, document);
      expect(await count(db, 'learning_documents'), 1);
      await personal.update(
        materialId: 'm',
        documentId: document,
        itemId: phrase,
        saved: false,
      );
      expect((await personal.load('m')).statusOf(phrase), StudyStatus.review);
      await personal.update(
        materialId: 'm',
        documentId: document,
        itemId: phrase,
        status: StudyStatus.unseen,
      );
      expect((await personal.load('m')).entries, isEmpty);
    });
    test(
      'vocabulary status permitted, bookmark delegated to word bank',
      () async {
        await personal.update(
          materialId: 'm',
          documentId: document,
          itemId: word,
          status: StudyStatus.mastered,
        );
        await expectLater(
          personal.update(
            materialId: 'm',
            documentId: document,
            itemId: word,
            saved: true,
          ),
          throwsStateError,
        );
        expect((await personal.load('m')).statusOf(word), StudyStatus.mastered);
        expect(await count(db, 'dictionary_saved_words'), 0);
      },
    );
    test('regenerated same id preserved, removed id unresolved, reappears without guessing', () async {
      await personal.update(
        materialId: 'm',
        documentId: document,
        itemId: phrase,
        status: StudyStatus.mastered,
        saved: true,
      );
      final next = await content.publish('m', revised());
      expect(next.documentId, isNot(document));
      expect((await personal.load('m')).saved(phrase), isTrue);
      await expectLater(
        personal.update(
          materialId: 'm',
          documentId: document,
          itemId: phrase,
          status: StudyStatus.learning,
        ),
        throwsStateError,
      );
      final json = jsonDecode(utf8.decode(revised())) as LearningJson;
      final items = (json['items'] as List).cast<LearningJson>();
      items.removeWhere((i) => i['itemId'] == phrase);
      final changed = await content.publish('m', utf8.encode(jsonEncode(json)));
      final snapshot = await content.current('m');
      expect(changed.documentId, isNot(next.documentId));
      final projected = projectLearningNotes(
        snapshot: snapshot,
        materialTitle: 'Synthetic',
        history: const [],
        pendingCount: 0,
      );
      expect(
        (await personal.load('m')).unlocated(projected.notes).single.itemId,
        phrase,
      );
      await expectLater(
        personal.update(
          materialId: 'm',
          documentId: changed.documentId,
          itemId: phrase,
          saved: false,
        ),
        throwsStateError,
      );
      await content.activate('m', next.documentId);
      expect((await personal.load('m')).statusOf(phrase), StudyStatus.mastered);
    });
    test(
      'same item in other material/owner isolated and reader denied',
      () async {
        await personal.setProfile(const LearnerProfile(level: LearnerCefr.b2));
        await personal.update(
          materialId: 'm',
          documentId: document,
          itemId: phrase,
          saved: true,
        );
        await seed(db, owner, 'other-m');
        await content.publish('other-m', original());
        expect((await personal.load('other-m')).entries, isEmpty);
        final foreign = SqlitePersonalLearningRepository(
          scope: other,
          database: db,
        );
        expect((await foreign.load('m')).entries, isEmpty);
        expect((await foreign.load('m')).profile.level, isNull);
        await expectLater(
          foreign.update(
            materialId: 'm',
            documentId: document,
            itemId: phrase,
            saved: true,
          ),
          throwsStateError,
        );
        final reader = SqlitePersonalLearningRepository(
          scope: AccountScope('reader', cloudUid: owner.ownerId),
          database: db,
        );
        expect((await reader.load('m')).canEdit, isFalse);
        await expectLater(
          reader.setProfile(const LearnerProfile(level: LearnerCefr.c1)),
          throwsStateError,
        );
        await expectLater(
          reader.update(
            materialId: 'm',
            documentId: document,
            itemId: phrase,
            saved: true,
          ),
          throwsStateError,
        );
      },
    );
    test(
      'scope revoked blocks all reads/writes, forged identity rejected',
      () async {
        var current = true;
        final guarded = SqlitePersonalLearningRepository(
          scope: owner,
          database: db,
          isCurrent: () => current,
        );
        await expectLater(
          guarded.update(
            materialId: 'm',
            documentId: document,
            itemId: 'f' * 64,
            status: StudyStatus.mastered,
          ),
          throwsStateError,
        );
        current = false;
        await expectLater(guarded.load('m'), throwsStateError);
        await expectLater(
          guarded.setProfile(const LearnerProfile()),
          throwsStateError,
        );
        expect((await personal.load('m')).entries, isEmpty);
      },
    );
    test('Riverpod commands refresh persisted state without reloading generated content', () async {
      final container = ProviderContainer.test(
        overrides: [
          accountScopeProvider.overrideWithValue(owner),
          localDatabaseProvider.overrideWith((ref) async => db),
        ],
      );
      final request = (
        ownerId: owner.ownerId,
        cloudUid: owner.cloudUid,
        materialId: 'm',
      );
      final sub = container.listen(
        personalLearningProvider(request),
        (_, _) {},
      );
      addTearDown(sub.close);
      expect(
        (await container.read(personalLearningProvider(request).future))
            .profile
            .level,
        isNull,
      );
      final actions = container.read(personalLearningActionsProvider);
      await actions.setProfile(
        request,
        const LearnerProfile(level: LearnerCefr.a2, recommended: true),
      );
      await container.pump();
      expect(
        (await container.read(personalLearningProvider(request).future))
            .profile
            .level,
        LearnerCefr.a2,
      );
      await actions.update(request, document, phrase, saved: true);
      await container.pump();
      expect(
        (await container.read(personalLearningProvider(request).future))
            .saved(phrase),
        isTrue,
      );
      await expectLater(
        actions.setProfile((
          ownerId: 'other',
          cloudUid: 'other',
          materialId: 'm',
        ), const LearnerProfile()),
        throwsStateError,
      );
    });
  });
  test('T-LC-09 migration v20 to v21 and disk restart preserve content and learner state', () async {
    final dir = await Directory.systemTemp.createTemp('personal-learning-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/db.sqlite');
    var db = LocalDatabase(NativeDatabase(file));
    await seed(db, owner, 'm');
    var content = SqliteLearningContentRepository(scope: owner, database: db);
    final doc = (await content.publish('m', original())).documentId;
    final phrase =
        (await content.current('m'))!.validated!.items
                .singleWhere((i) => i['kind'] == 'expression')['itemId']
            as String;
    await db.customStatement('DROP TABLE learner_items');
    await db.customStatement('DROP TABLE learner_profiles');
    await db.customStatement('PRAGMA user_version=20');
    await db.close();
    db = LocalDatabase(NativeDatabase(file));
    addTearDown(db.close);
    var repo = SqlitePersonalLearningRepository(scope: owner, database: db);
    expect(
      (await db.customSelect('PRAGMA user_version').getSingle()).read<int>(
        'user_version',
      ),
      db.schemaVersion,
    );
    expect(await count(db, 'materials'), 1);
    expect(await count(db, 'learning_documents'), 1);
    await repo.setProfile(
      const LearnerProfile(level: LearnerCefr.c1, recommended: true),
    );
    await repo.update(
      materialId: 'm',
      documentId: doc,
      itemId: phrase,
      status: StudyStatus.learning,
      saved: true,
    );
    await db.close();
    db = LocalDatabase(NativeDatabase(file));
    addTearDown(db.close);
    repo = SqlitePersonalLearningRepository(scope: owner, database: db);
    expect((await repo.load('m')).profile.level, LearnerCefr.c1);
    expect((await repo.load('m')).saved(phrase), isTrue);
    expect((await repo.load('m')).statusOf(phrase), StudyStatus.learning);
    content = SqliteLearningContentRepository(scope: owner, database: db);
    expect((await content.current('m'))!.revision.documentId, doc);
  });
  for (final legacyVersion in [21, 22]) {
    test(
      'merged v23 migration preserves either branch v$legacyVersion',
      () async {
        final dir = await Directory.systemTemp.createTemp('elp-merge-v23-');
        final file = File('${dir.path}/db.sqlite');
        var db = LocalDatabase(NativeDatabase(file));
        addTearDown(() async {
          await db.close();
          await dir.delete(recursive: true);
        });
        await seed(db, owner, 'm');
        final content = SqliteLearningContentRepository(
          scope: owner,
          database: db,
        );
        String? document;
        if (legacyVersion == 21) {
          document = (await content.publish('m', original())).documentId;
          await SqlitePersonalLearningRepository(
            scope: owner,
            database: db,
          ).setProfile(const LearnerProfile(level: LearnerCefr.b1));
          for (final table in [
            'dictionary_remote_context_projections',
            'offline_download_requests',
            'cloud_material_catalog',
          ]) {
            await db.customStatement('DROP TABLE $table');
          }
          await db.customStatement(
            'ALTER TABLE materials DROP COLUMN duration_ms',
          );
          await db.customStatement(
            'ALTER TABLE materials DROP COLUMN downloaded_at_ms',
          );
        } else {
          await db.customStatement(
            "UPDATE materials SET duration_ms=1234 WHERE id='m'",
          );
          for (final table in [
            'learner_items',
            'learner_profiles',
            'learning_remote_pending',
            'learning_occurrences',
            'learning_items',
            'learning_current',
            'learning_documents',
          ]) {
            await db.customStatement('DROP TABLE $table');
          }
        }
        await db.customStatement('PRAGMA user_version=$legacyVersion');
        await db.close();
        db = LocalDatabase(NativeDatabase(file));
        expect(
          (await db.customSelect('PRAGMA user_version').getSingle()).read<int>(
            'user_version',
          ),
          db.schemaVersion,
        );
        expect(await count(db, 'materials'), 1);
        for (final table in [
          'dictionary_remote_context_projections',
          'offline_download_requests',
          'cloud_material_catalog',
          'learning_documents',
          'learning_remote_pending',
          'learner_profiles',
          'learner_items',
        ]) {
          expect(
            await count(db, table),
            table == 'learning_documents' && legacyVersion == 21
                ? 1
                : table == 'learner_profiles' && legacyVersion == 21
                ? 1
                : 0,
          );
        }
        if (legacyVersion == 21) {
          final restored = SqliteLearningContentRepository(
            scope: owner,
            database: db,
          );
          expect((await restored.current('m'))!.revision.documentId, document);
          expect(
            (await SqlitePersonalLearningRepository(
              scope: owner,
              database: db,
            ).load('m')).profile.level,
            LearnerCefr.b1,
          );
        } else {
          expect(
            (await db
                    .customSelect(
                      "SELECT duration_ms FROM materials WHERE id='m'",
                    )
                    .getSingle())
                .read<int>('duration_ms'),
            1234,
          );
        }
        expect(
          await db.customSelect('PRAGMA foreign_key_check').get(),
          isEmpty,
        );
      },
    );
  }
}

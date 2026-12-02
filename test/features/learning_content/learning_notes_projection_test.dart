import 'dart:convert';

import 'package:drift/native.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:english_learning_player/core/db/account_scope.dart';
import 'package:english_learning_player/core/db/account_database_providers.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/features/learning_content/data/sqlite_learning_content_repository.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_notes.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_document.dart';
import 'package:english_learning_player/features/learning_content/learning_content_dependencies.dart';
import 'package:english_learning_player/features/learning_content/learning_content_repository.dart';
import 'package:english_learning_player/features/learning_content/learning_notes_view_model.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'learning_repository_test.dart' show seed, original, revised, scope;

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late LocalDatabase db;
  late SqliteLearningContentRepository repo;
  setUp(() async {
    db = LocalDatabase(NativeDatabase.memory());
    repo = SqliteLearningContentRepository(scope: scope, database: db);
    await seed(db, scope, 'm', offset: 250);
  });
  tearDown(() async => db.close());

  const request = (
    ownerId: 'owner-a',
    cloudUid: 'owner-a',
    materialId: 'm',
    materialTitle: 'Synthetic news',
    documentId: null as String?,
  );
  Future<LearningNotesState> project() async => projectLearningNotes(
    snapshot: await repo.current('m'),
    materialTitle: 'Synthetic news',
    history: await repo.history('m'),
    pendingCount: await repo.pendingCount('m'),
  );

  test('T-LC-06 real projection separates vocabulary and expressions and preserves original cue range', () async {
    await repo.publish('m', original());
    final data = await project();
    expect(data.isCurrent, isTrue);
    expect(data.notes.length, 4);
    final word = data.filter(LearningNotesCategory.vocabulary).single;
    final phrase = data.filter(LearningNotesCategory.expression).single;
    expect(word.lemma, 'fire');
    expect(word.partOfSpeech, 'noun');
    expect(phrase.alternatives, ['face criticism']);
    expect(word.contexts.single.english, 'Dr. Lee will come under fire today.');
    expect(word.contexts.single.matchedText, 'fire');
    expect(word.contexts.single.translations, isNotEmpty);
    expect(word.contexts.single.originalContext!.startMs, 1250);
    expect(word.contexts.single.originalContext!.endMs, 6250);
    expect(word.contexts.single.cueIds.length, 1);
    expect(phrase.contexts.single.cueIds.length, 2);
    expect(
      data.filter(LearningNotesCategory.vocabulary, cueId: 'unknown'),
      isEmpty,
    );
    expect(
      data
          .filter(
            LearningNotesCategory.expression,
            cueId: phrase.contexts.single.cueIds.first,
          )
          .length,
      1,
    );
  });

  test('T-LC-06 projects grammar rule and long sentence from real repository; filters intersect', () async {
    final payload = jsonDecode(utf8.decode(original())) as LearningJson;
    final items = (payload['items'] as List).cast<LearningJson>();
    final grammar = items.singleWhere((item) => item['kind'] == 'grammar');
    final details = grammar['details'] as LearningJson;
    details['commonMistakes'] = [
      {'english': 'He will comes.', 'zhTw': 'will 後接原形 come。'},
    ];
    grammar['cefrEstimate'] = 'A2';
    final analysis = items.singleWhere(
      (item) => item['kind'] == 'sentenceAnalysis',
    );
    analysis['cefrEstimate'] = null;
    await repo.publish('m', utf8.encode(jsonEncode(payload)));
    final data = await project();
    final g = data.filter(LearningNotesCategory.grammar).single;
    final a = data.filter(LearningNotesCategory.sentenceAnalysis).single;
    expect(g.grammar!.rule, 'will + 原形動詞');
    expect(g.grammar!.structure, '主詞 + will + 動詞');
    expect(g.grammar!.rewrite, 'Dr. Lee is going to come under fire today.');
    expect(g.grammar!.commonMistakes.single.english, 'He will comes.');
    expect(g.grammar!.commonMistakes.single.zhTw, 'will 後接原形 come。');
    expect(
      a.sentenceAnalysis!.mainClause,
      'Dr. Lee will come under fire today.',
    );
    expect(a.sentenceAnalysis!.steps.single.text, 'will come');
    expect(a.sentenceAnalysis!.steps.single.explanation, '未來式。');
    expect(g.contexts.single.cueIds.length, 1);
    expect(a.contexts.single.cueIds.length, 2);
    expect(
      data
          .filter(
            LearningNotesCategory.grammar,
            level: LearningNotesLevel.a2,
            cueId: g.contexts.single.cueIds.first,
          )
          .single
          .id,
      g.id,
    );
    expect(
      data.filter(LearningNotesCategory.grammar, level: LearningNotesLevel.b2),
      isEmpty,
    );
    expect(
      data.filter(
        LearningNotesCategory.grammar,
        level: LearningNotesLevel.a2,
        cueId: 'missing',
      ),
      isEmpty,
    );
    expect(
      data
          .filter(
            LearningNotesCategory.sentenceAnalysis,
            level: LearningNotesLevel.unknown,
          )
          .single
          .id,
      a.id,
    );
    expect(
      data.filter(
        LearningNotesCategory.sentenceAnalysis,
        level: LearningNotesLevel.c2,
      ),
      isEmpty,
    );
    expect(() => g.grammar!.commonMistakes.clear(), throwsUnsupportedError);
    expect(() => a.sentenceAnalysis!.steps.clear(), throwsUnsupportedError);
    expect(g.lemma, isNull);
    expect(a.lemma, isNull);
  });

  test(
    'T-LC-06 stale and invalid payloads cannot produce source context',
    () async {
      await repo.publish('m', original());
      await db.customStatement(
        "UPDATE subtitle_cues SET text='changed' WHERE owner_id='owner-a' AND track_id='m-en' AND ordinal=1",
      );
      final stale = await project();
      expect(stale.availability, LearningAvailability.regenerate);
      expect(stale.notes.length, 4);
      expect(
        stale.notes.every(
          (n) => n.contexts.every(
            (c) =>
                c.originalContext == null &&
                c.cueIds.isEmpty &&
                c.translations.isEmpty,
          ),
        ),
        isTrue,
      );
      await db.customStatement(
        "UPDATE learning_documents SET payload_json='{}'",
      );
      final invalid = await project();
      expect(invalid.availability, LearningAvailability.invalid);
      expect(invalid.notes, isEmpty);
    },
  );

  test('T-LC-06 provider reads one scoped snapshot and rechecks before dictionary context', () async {
    final revision = await repo.publish('m', original());
    final container = ProviderContainer.test(
      overrides: [
        accountScopeProvider.overrideWithValue(scope),
        learningContentRepositoryProvider.overrideWith((ref) async => repo),
      ],
    );
    final subscription = container.listen(
      learningNotesProvider(request),
      (_, _) {},
    );
    addTearDown(subscription.close);
    final data = await container.read(learningNotesProvider(request).future);
    final note = data.filter(LearningNotesCategory.vocabulary).single;
    final contextRequest = (
      ownerId: scope.ownerId,
      cloudUid: scope.cloudUid,
      materialId: 'm',
      materialTitle: 'Synthetic news',
      documentId: revision.documentId,
    );
    final lookup = container.read(learningDictionaryContextProvider);
    expect(
      (await lookup(contextRequest, note.id, 0))!.english,
      note.contexts.single.english,
    );
    expect(await lookup(contextRequest, note.id, 1), isNull);
    await repo.publish('m', revised());
    expect(await lookup(contextRequest, note.id, 0), isNull);
    // The panel will keep its immutable old display until explicitly refreshed.
    container.invalidate(learningNotesProvider(request));
    expect(
      (await container.read(learningNotesProvider(request).future)).documentId,
      isNot(revision.documentId),
    );
  });

  test('T-LC-06 account mismatch refuses repository lookup', () async {
    final container = ProviderContainer.test(
      overrides: [
        accountScopeProvider.overrideWithValue(AccountScope('other')),
        learningContentRepositoryProvider.overrideWith((ref) async => repo),
      ],
    );
    final listener = container.listen(
      learningNotesProvider(request),
      (_, _) {},
    );
    addTearDown(listener.close);
    await expectLater(
      container.read(learningNotesProvider(request).future),
      throwsStateError,
    );
  });
}

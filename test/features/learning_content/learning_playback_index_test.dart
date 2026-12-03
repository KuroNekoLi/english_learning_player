import 'package:drift/native.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:english_learning_player/core/db/account_scope.dart';
import 'package:english_learning_player/core/db/account_database_providers.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/features/learning_content/data/sqlite_learning_content_repository.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_playback_index.dart';
import 'package:english_learning_player/features/learning_content/learning_content_dependencies.dart';
import 'package:english_learning_player/features/learning_content/learning_content_repository.dart';
import 'package:english_learning_player/features/learning_content/learning_playback_dependencies.dart';
import 'package:english_learning_player/features/library/data/sqlite_subtitle_track_store.dart';
import 'package:english_learning_player/features/subtitles/domain/subtitle_models.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'learning_repository_test.dart' show seed, original, revised, scope;

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late LocalDatabase db;
  late SqliteLearningContentRepository repo;
  late SqliteSubtitleTrackStore store;
  late SubtitleTrack english, chinese;
  late LearningPlaybackRequest request;
  setUp(() async {
    db = LocalDatabase(NativeDatabase.memory());
    repo = SqliteLearningContentRepository(scope: scope, database: db);
    store = SqliteSubtitleTrackStore(scope, db);
    await seed(db, scope, 'm', offset: 250);
    final tracks = await store.listSubtitleTracks('m');
    english = tracks.singleWhere((t) => t.languageTag == 'en');
    chinese = tracks.singleWhere((t) => t.languageTag == 'zh-TW');
    request = (
      ownerId: scope.ownerId,
      cloudUid: scope.cloudUid,
      materialId: 'm',
      english: english,
      chinese: chinese,
    );
  });
  tearDown(() async => db.close());

  test('T-LC-05 whitespace normalization maps exact UTF16 offsets including surrogate pairs', () {
    const raw = '  A  🐈\n  come\tunder fire.  ';
    final display = CueDisplayText(raw);
    expect(display.text, 'A 🐈 come under fire.');
    final start = raw.indexOf('come'), end = raw.indexOf('fire') + 4;
    final range = display.range(start, end)!;
    expect(display.text.substring(range.start, range.end), 'come under fire');
    final cat = raw.indexOf('🐈');
    expect(display.range(cat, cat + 1), isNull);
    expect(display.range(0, 4), isNull);
  });

  test(
    'T-LC-05 verified cross-cue spans and expression priority over word',
    () async {
      final published = await repo.publish('m', original());
      final snapshot = await repo.current('m');
      final index = LearningPlaybackIndex.build(snapshot, english, chinese)!;
      expect(index.documentId, published.documentId);
      final first = english.cues.first, second = english.cues[1];
      final a = index.highlights(first.id, first.text).single;
      final b = index.highlights(second.id, second.text).single;
      expect(a.kind, LearningItemKind.expression);
      expect(b.kind, LearningItemKind.expression);
      expect(first.text.substring(a.start, a.end), 'come');
      expect(second.text.substring(b.start, b.end), 'under fire');
      expect(a.itemId, b.itemId);
      expect(a.occurrenceIndex, b.occurrenceIndex);
      expect(index.highlights(second.id, 'under fire today. changed'), isEmpty);
      expect(index.highlights('unknown', first.text), isEmpty);
      final items = index.itemsForCue(first.id, first.text);
      expect(
        items.map((h) => h.kind),
        containsAll([
          LearningItemKind.expression,
          LearningItemKind.grammar,
          LearningItemKind.sentenceAnalysis,
        ]),
      );
      expect(index.itemsForCue(first.id, 'changed'), isEmpty);
      expect(index.itemsForCue('unknown', first.text), isEmpty);
      expect(
        index.itemsForCue(second.id, second.text).map((h) => h.kind),
        contains(LearningItemKind.vocabulary),
      );
    },
  );

  test('T-LC-05 fail closed for different material, track, offset, translation, stale data', () async {
    await repo.publish('m', original());
    final snapshot = await repo.current('m');
    expect(
      LearningPlaybackIndex.build(
        snapshot,
        english.copyWith(offsetMs: 500),
        chinese,
      ),
      isNull,
    );
    expect(LearningPlaybackIndex.build(snapshot, english, null), isNull);
    expect(
      LearningPlaybackIndex.build(
        snapshot,
        english.copyWith(isSelected: false),
        chinese,
      ),
      isNull,
    );
    await seed(db, scope, 'other', offset: 250);
    final other = (await store.listSubtitleTracks('other'))
        .firstWhere((t) => t.languageTag == 'en');
    expect(LearningPlaybackIndex.build(snapshot, other, chinese), isNull);
    await db.customStatement(
      "UPDATE subtitle_cues SET text='changed' WHERE owner_id='owner-a' AND track_id='m-en' AND ordinal=1",
    );
    expect(
      LearningPlaybackIndex.build(await repo.current('m'), english, chinese),
      isNull,
    );
  });

  test('T-LC-05 commit notifications invalidate snapshot cache across repository instances', () async {
    final first = await repo.publish('m', original());
    final container = ProviderContainer.test(
      overrides: [
        accountScopeProvider.overrideWithValue(scope),
        learningContentRepositoryProvider.overrideWith((ref) async => repo),
      ],
    );
    final provider = learningPlaybackIndexProvider(request);
    final subscription = container.listen(provider, (_, _) {});
    addTearDown(subscription.close);
    final firstIndex = (await container.read(provider.future))!;
    expect(firstIndex.documentId, first.documentId);
    expect(
      identical(await container.read(provider.future), firstIndex),
      isTrue,
    );
    for (var i = 0; i < 1000; i++) {
      expect(
        firstIndex
            .highlights(english.cues.first.id, english.cues.first.text)
            .length,
        1,
      );
    }
    final writer = SqliteLearningContentRepository(scope: scope, database: db);
    final next = await writer.publish('m', revised());
    await Future<void>.delayed(Duration.zero);
    await container.pump();
    expect(
      (await container.read(provider.future))!.documentId,
      next.documentId,
    );
    await store.saveSubtitleTrack(
      english.copyWith(offsetMs: 500),
      manual: true,
      queueForPublication: false,
    );
    await Future<void>.delayed(Duration.zero);
    await container.pump();
    expect(await container.read(provider.future), isNull);
  });

  test('T-LC-05 rejected publication does not notify observers', () async {
    final events = <void>[];
    final sub = repo.changes.listen(events.add);
    addTearDown(sub.cancel);
    await expectLater(repo.publish('m', [123, 125]), throwsA(anything));
    await Future<void>.delayed(Duration.zero);
    expect(events, isEmpty);
  });

  test('T-LC-05 clip resolves full original sentence, applies offset once and duration clamp', () async {
    final published = await repo.publish('m', original());
    final snapshot = (await repo.current('m'))!;
    final id =
        snapshot.validated!.items.singleWhere(
              (i) => i['kind'] == 'expression',
            )['itemId']
            as String;
    final container = ProviderContainer.test(
      overrides: [
        accountScopeProvider.overrideWithValue(scope),
        learningContentRepositoryProvider.overrideWith((ref) async => repo),
      ],
    );
    final resolve = container.read(learningClipRangeProvider);
    final range = (await resolve(request, published.documentId, id, 0, 5000))!;
    expect(range.startMs, 1250);
    expect(range.endMs, 5000);
    expect(await resolve(request, published.documentId, id, 99, 5000), isNull);
    expect(await resolve(request, published.documentId, id, 0, 1000), isNull);
    await repo.publish('m', revised());
    expect(await resolve(request, published.documentId, id, 0, 10000), isNull);
  });

  test('T-LC-05 other account cannot load index or resolve clip', () async {
    final published = await repo.publish('m', original());
    final container = ProviderContainer.test(
      overrides: [
        accountScopeProvider.overrideWithValue(AccountScope('other')),
        learningContentRepositoryProvider.overrideWith((ref) async => repo),
      ],
    );
    expect(
      await container.read(learningPlaybackIndexProvider(request).future),
      isNull,
    );
    expect(
      await container.read(learningClipRangeProvider)(
        request,
        published.documentId,
        'unknown',
        0,
        5000,
      ),
      isNull,
    );
  });
}

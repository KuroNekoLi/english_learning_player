import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:english_learning_player/core/db/account_database_providers.dart';
import 'package:english_learning_player/core/db/account_database_service.dart';
import 'package:english_learning_player/core/db/account_scope.dart';
import 'package:english_learning_player/features/dictionary/dictionary_dependencies.dart';
import 'package:english_learning_player/features/dictionary/domain/original_word_context.dart';
import 'package:english_learning_player/features/dictionary/domain/saved_dictionary_word.dart';
import 'package:english_learning_player/features/dictionary/domain/word.dart';
import 'package:english_learning_player/features/listening_edition/edition_repository.dart';
import 'package:english_learning_player/features/listening_edition/edition_view_model.dart';
import 'package:english_learning_player/features/listening_edition/news/news_catalog.dart';
import 'package:english_learning_player/features/listening_edition/news/news_view_model.dart';
import 'package:english_learning_player/features/review/data/review_repository.dart';
import 'package:english_learning_player/features/review/domain/fsrs_scheduler.dart';
import 'package:english_learning_player/features/review/domain/review_models.dart';
import 'package:english_learning_player/features/review/review_providers.dart';
import 'package:english_learning_player/features/review/services/review_legacy_backfill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('Drift v35 upgrades cleanly to v36 with owner-isolated review tables', () async {
    final root = await Directory.systemTemp.createTemp('elp-review-v36-');
    addTearDown(() => root.delete(recursive: true));
    final storage = AccountDatabaseService(supportDirectory: root);
    final scope = AccountScope('alice');
    var db = await storage.open(scope);
    expect(db.schemaVersion, 36);

    // Simulate pre-v36 database and reopen to verify onUpgrade creates tables.
    await db.customStatement('DROP TABLE IF EXISTS review_sync_outbox');
    await db.customStatement('DROP TABLE IF EXISTS habit_daily_activity');
    await db.customStatement('DROP TABLE IF EXISTS review_logs');
    await db.customStatement('DROP TABLE IF EXISTS review_cards');
    await db.customStatement('PRAGMA user_version = 35');
    await db.close();

    db = await storage.open(scope);
    addTearDown(db.close);
    final alice = ReviewRepository(db, ownerId: 'alice');
    final bob = ReviewRepository(db, ownerId: 'bob');
    final now = DateTime.utc(2026, 12, 26, 8);
    final cardId = reviewCardId(ReviewSourceKind.wordBank, 'resilient');
    final card = ReviewCard(
      cardId: cardId,
      ownerId: 'alice',
      sourceKind: ReviewSourceKind.wordBank,
      sourceKey: 'resilient',
      term: 'resilient',
      meaning: '有韌性的',
      englishSentence: 'She stayed resilient.',
      chineseSentence: '她保持韌性。',
      fsrs: FsrsCardState.initial(dueAtMs: now.millisecondsSinceEpoch),
      revision: 1,
      updatedAtMs: now.millisecondsSinceEpoch,
      opId: '11111111-1111-1111-1111-111111111111',
    );
    await alice.upsertCard(card);
    expect(await alice.listCards(), hasLength(1));
    expect(await bob.listCards(), isEmpty);
  });

  test('recordReview updates FSRS, logs, habit counters, and skips outbox when readOnly', () async {
    final root = await Directory.systemTemp.createTemp('elp-review-ops-');
    addTearDown(() => root.delete(recursive: true));
    final storage = AccountDatabaseService(supportDirectory: root);
    final db = await storage.open(AccountScope('alice'));
    addTearDown(db.close);
    final repo = ReviewRepository(db, ownerId: 'alice');
    final now = DateTime.utc(2026, 12, 26, 8);
    final cardId = reviewCardId(ReviewSourceKind.newsroomVocab, 'v1');
    final card = ReviewCard(
      cardId: cardId,
      ownerId: 'alice',
      sourceKind: ReviewSourceKind.newsroomVocab,
      sourceKey: 'v1',
      term: 'enacted a law',
      meaning: '頒布法律',
      englishSentence: 'Parliament enacted a law.',
      chineseSentence: '國會頒布了一項法律。',
      fsrs: FsrsCardState.initial(dueAtMs: now.millisecondsSinceEpoch),
      revision: 1,
      updatedAtMs: now.millisecondsSinceEpoch,
      opId: '11111111-1111-1111-1111-111111111111',
    );
    await repo.upsertCard(card, enqueueSync: false);

    // Writable review enqueues outbox
    final first = await repo.recordReview(
      card: card,
      rating: FsrsRating.good,
      now: now,
    );
    expect(first.card.fsrs.reps, 1);
    expect(await repo.pendingOutbox(), hasLength(3));

    // Read-only review updates local DB without enqueueing sync outbox
    final beforeCount = (await repo.pendingOutbox()).length;
    await repo.recordReview(
      card: first.card,
      rating: FsrsRating.easy,
      now: now.add(const Duration(days: 3)),
      readOnly: true,
    );
    expect((await repo.pendingOutbox()).length, beforeCount);

    // Merge remote offline log idempotently
    final merged = await repo.mergeRemoteLogs(
      cardId: cardId,
      remoteLogs: [
        first.log,
        ReviewLogEntry(
          logId: '99999999-9999-9999-9999-999999999999',
          cardId: cardId,
          rating: FsrsRating.easy,
          contextType: 'revisit_new',
          assisted: false,
          slowed: false,
          reviewedAtMs: now.add(const Duration(days: 5)).millisecondsSinceEpoch,
        ),
      ],
    );
    expect(merged, isTrue);
    expect((await repo.listLogs(cardId: cardId)), hasLength(3));

    // Monotonic habit merge never decreases counters
    final dayKey = localDayKey(now);
    await repo.mergeRemoteHabitDay(
      DailyHabitActivity(
        localDay: dayKey,
        listeningSeconds: 180,
        reviewsDone: 0,
        articlesDone: 2,
        goalMinutes: 5,
        updatedAtMs: now.millisecondsSinceEpoch,
      ),
    );
    final mergedDay = (await repo.recentHabitDays())[dayKey]!;
    expect(mergedDay.listeningSeconds, 180);
    expect(mergedDay.reviewsDone, 1);
    expect(mergedDay.articlesDone, 2);
  });

  test('backfillLegacyReviewCards imports WordBank entries idempotently', () async {
    final root = await Directory.systemTemp.createTemp('elp-review-backfill-');
    addTearDown(() => root.delete(recursive: true));
    final storage = AccountDatabaseService(supportDirectory: root);
    final db = await storage.open(AccountScope('alice'));
    addTearDown(db.close);
    final repo = ReviewRepository(db, ownerId: 'alice');
    final word = SavedDictionaryWord(
      word: const Word(
        word: 'downgrade',
        pronunciations: WordPronunciations(),
        entries: [
          WordEntry(
            partOfSpeech: 'noun',
            definitions: [
              WordDefinition(
                enDefinition: 'A reduction in rating.',
                zhDefinition: '調降評等',
                examples: [],
              ),
            ],
          ),
        ],
      ),
      originalContext: const OriginalWordContext(
        materialId: 'bbc_1',
        materialTitle: 'Markets',
        startMs: 1000,
        endMs: 4000,
        english: 'A credit downgrade hit the bond.',
        translations: ['信用降評衝擊債券。'],
      ),
    );
    final first = await backfillLegacyReviewCards(
      repository: repo,
      journal: const Journal(),
      articles: const [],
      wordBank: [word],
      now: DateTime.utc(2026, 12, 26),
    );
    final second = await backfillLegacyReviewCards(
      repository: repo,
      journal: const Journal(),
      articles: const [],
      wordBank: [word],
      now: DateTime.utc(2026, 12, 26),
    );
    expect(first, 1);
    expect(second, 0);
    final saved = (await repo.listCards()).single;
    expect(saved.term, 'downgrade');
    expect(saved.meaning, '調降評等');
    expect(saved.hasOriginalAudio, isTrue);
  });

  test('ReviewDashboardNotifier submitRating and recordListening run without ref.watch errors', () async {
    SharedPreferences.setMockInitialValues({});
    final root = await Directory.systemTemp.createTemp('elp-review-notifier-');
    addTearDown(() => root.delete(recursive: true));
    final storage = AccountDatabaseService(supportDirectory: root);
    final db = await storage.open(AccountScope('alice'));
    addTearDown(db.close);
    final repo = ReviewRepository(db, ownerId: 'alice');
    final now = DateTime.utc(2026, 12, 26, 8);
    final card = ReviewCard(
      cardId: reviewCardId(ReviewSourceKind.wordBank, 'momentum'),
      ownerId: 'alice',
      sourceKind: ReviewSourceKind.wordBank,
      sourceKey: 'momentum',
      term: 'momentum',
      meaning: '動能',
      englishSentence: 'The project gained momentum.',
      chineseSentence: '專案獲得動能。',
      fsrs: FsrsCardState.initial(dueAtMs: now.millisecondsSinceEpoch),
      revision: 1,
      updatedAtMs: now.millisecondsSinceEpoch,
      opId: '33333333-3333-3333-3333-333333333333',
    );
    await repo.upsertCard(card, enqueueSync: false);
    final edRepo = await EditionRepository.open();
    final container = ProviderContainer(
      overrides: [
        accountScopeProvider.overrideWithValue(AccountScope('alice')),
        reviewRepositoryProvider.overrideWith((ref) async => repo),
        editionRepositoryProvider.overrideWithValue(edRepo),
        newsProvider.overrideWith(() => _EmptyNews()),
        savedDictionaryWordsProvider.overrideWith((ref) async => const []),
      ],
    );
    addTearDown(container.dispose);

    final sub = container.listen(reviewDashboardProvider, (_, _) {});
    addTearDown(sub.close);
    await container.read(reviewDashboardProvider.future);
    final notifier = container.read(reviewDashboardProvider.notifier);
    await notifier.submitRating(card: card, rating: FsrsRating.good);
    await notifier.recordListening(addSeconds: 120, articleCompleted: true);

    final updated = await repo.listCards();
    expect(updated.single.fsrs.reps, 1);
    final today = (await repo.recentHabitDays())[localDayKey(DateTime.now())];
    expect(today?.reviewsDone, 1);
    expect(today?.listeningSeconds, 120);
    expect(today?.articlesDone, 1);
  });
}

class _EmptyNews extends NewsCatalog {
  @override
  Future<List<Article>> build() async => const [];
}

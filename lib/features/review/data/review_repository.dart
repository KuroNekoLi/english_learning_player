import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../core/db/local_database.dart';
import '../domain/fsrs_scheduler.dart';
import '../domain/review_models.dart';

const _uuid = Uuid();

final class ReviewRepository {
  const ReviewRepository(
    this._db, {
    required this.ownerId,
    this.scheduler = const FsrsScheduler(),
  });

  final LocalDatabase _db;
  final String ownerId;
  final FsrsScheduler scheduler;

  Future<List<ReviewCard>> listCards({bool includeArchived = false}) async {
    final sql = includeArchived
        ? 'SELECT * FROM review_cards WHERE owner_id = ? ORDER BY due_at_ms ASC'
        : 'SELECT * FROM review_cards WHERE owner_id = ? AND archived = 0 ORDER BY due_at_ms ASC';
    final rows = await _db
        .customSelect(sql, variables: [Variable.withString(ownerId)])
        .get();
    return rows.map(_rowToCard).toList(growable: false);
  }

  Future<List<ReviewCard>> dueCards(
    DateTime now, {
    int newLimit = 15,
    int reviewLimit = 50,
  }) async {
    final all = await listCards();
    final nowMs = now.millisecondsSinceEpoch;
    final dueReviews = <ReviewCard>[];
    final fresh = <ReviewCard>[];
    for (final card in all) {
      if (card.fsrs.stage == FsrsCardStage.newCard) {
        if (card.fsrs.dueAtMs <= nowMs) fresh.add(card);
      } else if (card.fsrs.dueAtMs <= nowMs) {
        dueReviews.add(card);
      }
    }
    return [
      ...dueReviews.take(reviewLimit),
      ...fresh.take(newLimit),
    ];
  }

  Future<List<ReviewLogEntry>> listLogs({
    String? cardId,
    int limit = 200,
  }) async {
    final rows = cardId == null
        ? await _db
              .customSelect(
                'SELECT * FROM review_logs WHERE owner_id = ? '
                'ORDER BY reviewed_at_ms DESC LIMIT ?',
                variables: [
                  Variable.withString(ownerId),
                  Variable.withInt(limit),
                ],
              )
              .get()
        : await _db
              .customSelect(
                'SELECT * FROM review_logs WHERE owner_id = ? AND card_id = ? '
                'ORDER BY reviewed_at_ms ASC LIMIT ?',
                variables: [
                  Variable.withString(ownerId),
                  Variable.withString(cardId),
                  Variable.withInt(limit),
                ],
              )
              .get();
    return rows.map(_rowToLog).toList(growable: false);
  }

  Future<Map<String, DailyHabitActivity>> recentHabitDays({
    int days = 35,
  }) async {
    final rows = await _db
        .customSelect(
          'SELECT * FROM habit_daily_activity WHERE owner_id = ? '
          'ORDER BY local_day DESC LIMIT ?',
          variables: [Variable.withString(ownerId), Variable.withInt(days)],
        )
        .get();
    return {
      for (final row in rows)
        row.read<String>('local_day'): DailyHabitActivity(
          localDay: row.read<String>('local_day'),
          listeningSeconds: row.read<int>('listening_seconds'),
          reviewsDone: row.read<int>('reviews_done'),
          articlesDone: row.read<int>('articles_done'),
          goalMinutes: row.read<int>('goal_minutes'),
          updatedAtMs: row.read<int>('updated_at_ms'),
        ),
    };
  }

  Future<void> upsertCard(ReviewCard card, {bool enqueueSync = true}) async {
    await _db.transaction(() async {
      await _writeCard(card);
      if (enqueueSync) {
        await _enqueue(
          entityType: 'reviewCard',
          entityId: card.cardId,
          opId: card.opId,
          payload: _cardPayload(card),
          nowMs: card.updatedAtMs,
        );
      }
    });
  }

  Future<({ReviewCard card, ReviewLogEntry log})> recordReview({
    required ReviewCard card,
    required FsrsRating rating,
    required DateTime now,
    String contextType = 'vocab_recall',
    bool assisted = false,
    bool slowed = false,
    int goalMinutes = 5,
    bool readOnly = false,
  }) => _db.transaction(() async {
    final nowMs = now.millisecondsSinceEpoch;
    final nextFsrs = scheduler.review(card.fsrs, rating, now);
    final opId = _uuid.v4();
    final updated = card.copyWith(
      fsrs: nextFsrs,
      revision: card.revision + 1,
      updatedAtMs: nowMs,
      opId: opId,
    );
    final log = ReviewLogEntry(
      logId: _uuid.v4(),
      cardId: card.cardId,
      rating: rating,
      contextType: contextType,
      assisted: assisted,
      slowed: slowed,
      reviewedAtMs: nowMs,
    );
    await _writeCard(updated);
    await _writeLog(log);
    final day = await _incrementHabit(
      now: now,
      addReviews: 1,
      goalMinutes: goalMinutes,
    );
    if (!readOnly) {
      await _enqueue(
        entityType: 'reviewCard',
        entityId: updated.cardId,
        opId: opId,
        payload: _cardPayload(updated),
        nowMs: nowMs,
      );
      await _enqueue(
        entityType: 'reviewLog',
        entityId: log.logId,
        opId: log.logId,
        payload: {...log.toJson(), 'ownerId': ownerId, 'schemaVersion': 1},
        nowMs: nowMs,
      );
      await _enqueue(
        entityType: 'habitDay',
        entityId: day.localDay,
        opId: _uuid.v4(),
        payload: _habitPayload(day),
        nowMs: nowMs,
      );
    }
    return (card: updated, log: log);
  });

  Future<DailyHabitActivity> recordListeningProgress({
    required DateTime now,
    required int addSeconds,
    bool articleCompleted = false,
    int goalMinutes = 5,
    bool readOnly = false,
  }) => _db.transaction(() async {
    final day = await _incrementHabit(
      now: now,
      addSeconds: addSeconds.clamp(0, 7200),
      addArticles: articleCompleted ? 1 : 0,
      goalMinutes: goalMinutes,
    );
    if (!readOnly) {
      await _enqueue(
        entityType: 'habitDay',
        entityId: day.localDay,
        opId: _uuid.v4(),
        payload: _habitPayload(day),
        nowMs: now.millisecondsSinceEpoch,
      );
    }
    return day;
  });

  Future<bool> mergeRemoteLogs({
    required String cardId,
    required List<ReviewLogEntry> remoteLogs,
  }) => _db.transaction(() async {
    var inserted = false;
    for (final log in remoteLogs) {
      if (log.cardId != cardId) continue;
      final exists = await _db
          .customSelect(
            'SELECT 1 FROM review_logs WHERE owner_id = ? AND log_id = ?',
            variables: [
              Variable.withString(ownerId),
              Variable.withString(log.logId),
            ],
          )
          .getSingleOrNull();
      if (exists != null) continue;
      await _writeLog(
        ReviewLogEntry(
          logId: log.logId,
          cardId: log.cardId,
          rating: log.rating,
          contextType: log.contextType,
          assisted: log.assisted,
          slowed: log.slowed,
          reviewedAtMs: log.reviewedAtMs,
          synced: true,
        ),
      );
      inserted = true;
    }
    if (!inserted) return false;
    final row = await _db
        .customSelect(
          'SELECT * FROM review_cards WHERE owner_id = ? AND card_id = ?',
          variables: [
            Variable.withString(ownerId),
            Variable.withString(cardId),
          ],
        )
        .getSingleOrNull();
    if (row == null) return false;
    final allLogs = await listLogs(cardId: cardId, limit: 1000);
    final replayed = replayLogsForCard(allLogs, scheduler: scheduler);
    final card = _rowToCard(row).copyWith(
      fsrs: replayed,
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    await _writeCard(card);
    return true;
  });

  Future<void> mergeRemoteHabitDay(DailyHabitActivity remote) async {
    final existing = (await _db
        .customSelect(
          'SELECT * FROM habit_daily_activity WHERE owner_id = ? AND local_day = ?',
          variables: [
            Variable.withString(ownerId),
            Variable.withString(remote.localDay),
          ],
        )
        .getSingleOrNull());
    final merged = DailyHabitActivity(
      localDay: remote.localDay,
      listeningSeconds: _maxInt(
        existing?.read<int>('listening_seconds') ?? 0,
        remote.listeningSeconds,
      ),
      reviewsDone: _maxInt(
        existing?.read<int>('reviews_done') ?? 0,
        remote.reviewsDone,
      ),
      articlesDone: _maxInt(
        existing?.read<int>('articles_done') ?? 0,
        remote.articlesDone,
      ),
      goalMinutes: remote.goalMinutes.clamp(5, 15),
      updatedAtMs: _maxInt(
        existing?.read<int>('updated_at_ms') ?? 0,
        remote.updatedAtMs,
      ),
    );
    await _writeHabit(merged, synced: true);
  }

  Future<List<Map<String, Object?>>> pendingOutbox({int limit = 50}) async {
    final rows = await _db
        .customSelect(
          "SELECT * FROM review_sync_outbox WHERE owner_id = ? AND state = 'queued' "
          'ORDER BY created_at_ms ASC LIMIT ?',
          variables: [Variable.withString(ownerId), Variable.withInt(limit)],
        )
        .get();
    return [
      for (final row in rows)
        {
          'opId': row.read<String>('op_id'),
          'entityType': row.read<String>('entity_type'),
          'entityId': row.read<String>('entity_id'),
          'payload': jsonDecode(row.read<String>('payload_json')),
        },
    ];
  }

  Future<void> markOutboxSynced(String opId) => _db.customStatement(
    "UPDATE review_sync_outbox SET state = 'synced' WHERE owner_id = ? AND op_id = ?",
    [ownerId, opId],
  );

  Future<DailyHabitActivity> _incrementHabit({
    required DateTime now,
    int addSeconds = 0,
    int addReviews = 0,
    int addArticles = 0,
    required int goalMinutes,
  }) async {
    final dayKey = localDayKey(now);
    final existing = await _db
        .customSelect(
          'SELECT * FROM habit_daily_activity WHERE owner_id = ? AND local_day = ?',
          variables: [
            Variable.withString(ownerId),
            Variable.withString(dayKey),
          ],
        )
        .getSingleOrNull();
    final updated = DailyHabitActivity(
      localDay: dayKey,
      listeningSeconds:
          (existing?.read<int>('listening_seconds') ?? 0) + addSeconds,
      reviewsDone: (existing?.read<int>('reviews_done') ?? 0) + addReviews,
      articlesDone: (existing?.read<int>('articles_done') ?? 0) + addArticles,
      goalMinutes: goalMinutes.clamp(5, 15),
      updatedAtMs: now.millisecondsSinceEpoch,
    );
    await _writeHabit(updated, synced: false);
    return updated;
  }

  Future<void> _writeCard(ReviewCard card) => _db.customStatement(
    '''INSERT INTO review_cards (
        owner_id, card_id, source_kind, source_key, term, meaning,
        english_sentence, chinese_sentence, material_id, cue_start_ms,
        cue_end_ms, has_original_audio, fsrs_state_json, due_at_ms,
        archived, revision, updated_at_ms, op_id
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(owner_id, card_id) DO UPDATE SET
        term = excluded.term,
        meaning = excluded.meaning,
        english_sentence = excluded.english_sentence,
        chinese_sentence = excluded.chinese_sentence,
        fsrs_state_json = excluded.fsrs_state_json,
        due_at_ms = excluded.due_at_ms,
        archived = excluded.archived,
        revision = excluded.revision,
        updated_at_ms = excluded.updated_at_ms,
        op_id = excluded.op_id''',
    [
      ownerId,
      card.cardId,
      card.sourceKind.wire,
      card.sourceKey,
      card.term,
      card.meaning,
      card.englishSentence,
      card.chineseSentence,
      card.materialId,
      card.cueStartMs,
      card.cueEndMs,
      card.hasOriginalAudio ? 1 : 0,
      jsonEncode(card.fsrs.toJson()),
      card.fsrs.dueAtMs,
      card.archived ? 1 : 0,
      card.revision,
      card.updatedAtMs,
      card.opId,
    ],
  );

  Future<void> _writeLog(ReviewLogEntry log) => _db.customStatement(
    '''INSERT OR IGNORE INTO review_logs (
        owner_id, log_id, card_id, rating, context_type,
        assisted, slowed, reviewed_at_ms, synced
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)''',
    [
      ownerId,
      log.logId,
      log.cardId,
      log.rating.value,
      log.contextType,
      log.assisted ? 1 : 0,
      log.slowed ? 1 : 0,
      log.reviewedAtMs,
      log.synced ? 1 : 0,
    ],
  );

  Future<void> _writeHabit(
    DailyHabitActivity day, {
    required bool synced,
  }) => _db.customStatement(
    '''INSERT INTO habit_daily_activity (
        owner_id, local_day, listening_seconds, reviews_done,
        articles_done, goal_minutes, updated_at_ms, synced
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(owner_id, local_day) DO UPDATE SET
        listening_seconds = excluded.listening_seconds,
        reviews_done = excluded.reviews_done,
        articles_done = excluded.articles_done,
        goal_minutes = excluded.goal_minutes,
        updated_at_ms = excluded.updated_at_ms,
        synced = excluded.synced''',
    [
      ownerId,
      day.localDay,
      day.listeningSeconds,
      day.reviewsDone,
      day.articlesDone,
      day.goalMinutes,
      day.updatedAtMs,
      synced ? 1 : 0,
    ],
  );

  Future<void> _enqueue({
    required String entityType,
    required String entityId,
    required String opId,
    required Map<String, dynamic> payload,
    required int nowMs,
  }) => _db.customStatement(
    '''INSERT OR IGNORE INTO review_sync_outbox (
        owner_id, op_id, entity_type, entity_id, payload_json,
        created_at_ms, attempts, state
      ) VALUES (?, ?, ?, ?, ?, ?, 0, 'queued')''',
    [ownerId, opId, entityType, entityId, jsonEncode(payload), nowMs],
  );

  Map<String, dynamic> _cardPayload(ReviewCard c) => {
    'schemaVersion': 1,
    'ownerId': ownerId,
    'cardId': c.cardId,
    'sourceKind': c.sourceKind.wire,
    'sourceKey': c.sourceKey,
    'payloadJson': jsonEncode({
      'term': c.term,
      'meaning': c.meaning,
      'english': c.englishSentence,
      'chinese': c.chineseSentence,
      'materialId': c.materialId,
      'fsrs': c.fsrs.toJson(),
      'archived': c.archived,
    }),
    'dueAtMs': c.fsrs.dueAtMs,
    'revision': c.revision,
    'updatedAtMs': c.updatedAtMs,
    'opId': c.opId,
  };

  Map<String, dynamic> _habitPayload(DailyHabitActivity d) => {
    'schemaVersion': 1,
    'ownerId': ownerId,
    'localDay': d.localDay,
    'listeningSeconds': d.listeningSeconds,
    'reviewsDone': d.reviewsDone,
    'articlesDone': d.articlesDone,
    'goalMinutes': d.goalMinutes,
    'updatedAtMs': d.updatedAtMs,
  };

  ReviewCard _rowToCard(QueryRow row) => ReviewCard(
    cardId: row.read<String>('card_id'),
    ownerId: row.read<String>('owner_id'),
    sourceKind: ReviewSourceKind.fromWire(row.read<String>('source_kind')),
    sourceKey: row.read<String>('source_key'),
    term: row.read<String>('term'),
    meaning: row.read<String>('meaning'),
    englishSentence: row.read<String>('english_sentence'),
    chineseSentence: row.read<String>('chinese_sentence'),
    materialId: row.read<String>('material_id'),
    cueStartMs: row.readNullable<int>('cue_start_ms'),
    cueEndMs: row.readNullable<int>('cue_end_ms'),
    hasOriginalAudio: row.read<int>('has_original_audio') == 1,
    fsrs: FsrsCardState.fromJson(
      jsonDecode(row.read<String>('fsrs_state_json')) as Map<String, dynamic>,
    ),
    archived: row.read<int>('archived') == 1,
    revision: row.read<int>('revision'),
    updatedAtMs: row.read<int>('updated_at_ms'),
    opId: row.read<String>('op_id'),
  );

  ReviewLogEntry _rowToLog(QueryRow row) => ReviewLogEntry(
    logId: row.read<String>('log_id'),
    cardId: row.read<String>('card_id'),
    rating: FsrsRating.fromValue(row.read<int>('rating')),
    contextType: row.read<String>('context_type'),
    assisted: row.read<int>('assisted') == 1,
    slowed: row.read<int>('slowed') == 1,
    reviewedAtMs: row.read<int>('reviewed_at_ms'),
    synced: row.read<int>('synced') == 1,
  );
}

int _maxInt(int a, int b) => a >= b ? a : b;

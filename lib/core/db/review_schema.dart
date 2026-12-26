import 'package:drift/drift.dart';

/// Drift Schema v36: owner-isolated FSRS-5 review cards, append-only logs,
/// daily commuter habit counters, and offline sync outbox.
Future<void> createReviewSchema(GeneratedDatabase db) async {
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS review_cards (
      owner_id TEXT NOT NULL,
      card_id TEXT NOT NULL CHECK (length(card_id) = 64),
      source_kind TEXT NOT NULL CHECK (
        source_kind IN ('newsroom_vocab', 'newsroom_sentence', 'word_bank')
      ),
      source_key TEXT NOT NULL,
      term TEXT NOT NULL,
      meaning TEXT NOT NULL,
      english_sentence TEXT NOT NULL,
      chinese_sentence TEXT NOT NULL,
      material_id TEXT NOT NULL DEFAULT '',
      cue_start_ms INTEGER,
      cue_end_ms INTEGER,
      has_original_audio INTEGER NOT NULL CHECK (has_original_audio IN (0, 1)),
      fsrs_state_json TEXT NOT NULL,
      due_at_ms INTEGER NOT NULL,
      archived INTEGER NOT NULL DEFAULT 0 CHECK (archived IN (0, 1)),
      revision INTEGER NOT NULL DEFAULT 1 CHECK (revision >= 1),
      updated_at_ms INTEGER NOT NULL,
      op_id TEXT NOT NULL,
      PRIMARY KEY (owner_id, card_id)
    )
  ''');
  await db.customStatement(
    'CREATE INDEX IF NOT EXISTS review_cards_due_idx '
    'ON review_cards (owner_id, archived, due_at_ms)',
  );
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS review_logs (
      owner_id TEXT NOT NULL,
      log_id TEXT NOT NULL,
      card_id TEXT NOT NULL CHECK (length(card_id) = 64),
      rating INTEGER NOT NULL CHECK (rating BETWEEN 1 AND 4),
      context_type TEXT NOT NULL,
      assisted INTEGER NOT NULL DEFAULT 0 CHECK (assisted IN (0, 1)),
      slowed INTEGER NOT NULL DEFAULT 0 CHECK (slowed IN (0, 1)),
      reviewed_at_ms INTEGER NOT NULL,
      synced INTEGER NOT NULL DEFAULT 0 CHECK (synced IN (0, 1)),
      PRIMARY KEY (owner_id, log_id)
    )
  ''');
  await db.customStatement(
    'CREATE INDEX IF NOT EXISTS review_logs_card_idx '
    'ON review_logs (owner_id, card_id, reviewed_at_ms)',
  );
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS habit_daily_activity (
      owner_id TEXT NOT NULL,
      local_day TEXT NOT NULL,
      listening_seconds INTEGER NOT NULL DEFAULT 0 CHECK (listening_seconds >= 0),
      reviews_done INTEGER NOT NULL DEFAULT 0 CHECK (reviews_done >= 0),
      articles_done INTEGER NOT NULL DEFAULT 0 CHECK (articles_done >= 0),
      goal_minutes INTEGER NOT NULL DEFAULT 5 CHECK (goal_minutes > 0),
      updated_at_ms INTEGER NOT NULL,
      synced INTEGER NOT NULL DEFAULT 0 CHECK (synced IN (0, 1)),
      PRIMARY KEY (owner_id, local_day)
    )
  ''');
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS review_sync_outbox (
      owner_id TEXT NOT NULL,
      op_id TEXT NOT NULL,
      entity_type TEXT NOT NULL CHECK (
        entity_type IN ('reviewCard', 'reviewLog', 'habitDay')
      ),
      entity_id TEXT NOT NULL,
      payload_json TEXT NOT NULL,
      created_at_ms INTEGER NOT NULL,
      attempts INTEGER NOT NULL DEFAULT 0,
      state TEXT NOT NULL DEFAULT 'queued',
      PRIMARY KEY (owner_id, op_id)
    )
  ''');
}

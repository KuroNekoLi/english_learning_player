import 'package:drift/drift.dart';

Future<void> createWordBankConflictSchema(GeneratedDatabase db) =>
    db.customStatement("""
  CREATE TABLE IF NOT EXISTS dictionary_word_conflicts(
    owner_id TEXT NOT NULL,op_id TEXT NOT NULL,word TEXT NOT NULL,
    local_json TEXT NOT NULL,remote_json TEXT NOT NULL,recorded_at_ms INTEGER NOT NULL,
    PRIMARY KEY(owner_id,op_id)
  )
""");

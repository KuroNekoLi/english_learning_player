import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

final class LearningOutboxEntry {
  static Future<void> enqueue({
    required DatabaseConnectionUser db,
    required String ownerId,
    required String materialId,
    required String documentId,
    required int nowMs,
    bool newIntent = false,
  }) async {
    final payload = jsonEncode({
      'schemaVersion': 1,
      'materialId': materialId,
      'documentId': documentId,
    });
    final opId = newIntent
        ? 'learning-${const Uuid().v4()}'
        : 'learning-${sha256.convert(utf8.encode(payload)).toString()}';
    await db.customStatement(
      '''
      INSERT OR IGNORE INTO sync_outbox
      (owner_id,op_id,entity_type,entity_id,operation,payload_version,payload_json,
       payload_hash,attempts,next_retry_at_ms,state,created_at_ms,updated_at_ms)
      VALUES (?,?,'learning',?,'publishLearning',1,?,?,0,?,'queued',?,?)
    ''',
      [
        ownerId,
        opId,
        materialId,
        payload,
        sha256.convert(utf8.encode(payload)).toString(),
        nowMs,
        nowMs,
        nowMs,
      ],
    );
  }
}

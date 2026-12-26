import 'dart:convert';

import '../../../core/firebase/firebase_endpoint.dart';
import '../../auth/data/firebase_identity_session.dart';
import '../data/review_repository.dart';
import '../domain/fsrs_scheduler.dart';
import '../domain/review_models.dart';

/// Best-effort cross-device sync for FSRS-5 review cards, append-only logs,
/// and daily commuter habit counters. Gracefully degrades offline or before
/// Phase 2 Firestore rules are deployed.
final class ReviewCloudSync {
  const ReviewCloudSync({
    required this.endpoint,
    required this.session,
    required this.http,
  });

  final FirebaseEndpoint endpoint;
  final FirebaseIdentitySession session;
  final FirebaseHttp http;

  Future<({int pushed, int pulled, bool available})> sync({
    required ReviewRepository repository,
    required String uid,
    required bool readOnly,
    required bool Function() isCurrent,
  }) async {
    if (!isCurrent() || session.uid != uid) {
      return (pushed: 0, pulled: 0, available: false);
    }
    var pushed = 0;
    if (!readOnly) {
      final outbox = await repository.pendingOutbox();
      for (final item in outbox) {
        if (!isCurrent() || session.uid != uid) break;
        final opId = item['opId'] as String;
        final entityType = item['entityType'] as String;
        final entityId = item['entityId'] as String;
        final payload = item['payload'] as Map<String, dynamic>;
        final collection = switch (entityType) {
          'reviewCard' => 'reviewCards',
          'reviewLog' => 'reviewLogs',
          _ => 'habitDays',
        };
        try {
          if (entityType == 'reviewLog') {
            await _createDocIdempotent(
              uid,
              ['users', uid, collection],
              entityId,
              payload,
            );
          } else {
            await _patchDoc(uid, [
              'users',
              uid,
              collection,
              entityId,
            ], payload);
          }
          await repository.markOutboxSynced(opId);
          pushed++;
        } catch (_) {
          // Stop early when offline or rules are not deployed yet.
          return (pushed: pushed, pulled: 0, available: false);
        }
      }
    }

    var pulled = 0;
    try {
      final remoteLogs = await _fetchCollection(uid, 'reviewLogs');
      final byCard = <String, List<ReviewLogEntry>>{};
      for (final fields in remoteLogs) {
        final logId = fields['logId'] as String?;
        final cardId = fields['cardId'] as String?;
        final rating = fields['rating'] as int?;
        final atMs = fields['reviewedAtMs'] as int?;
        if (logId == null || cardId == null || rating == null || atMs == null) {
          continue;
        }
        byCard.putIfAbsent(cardId, () => []).add(
          ReviewLogEntry(
            logId: logId,
            cardId: cardId,
            rating: FsrsRating.fromValue(rating),
            contextType: (fields['contextType'] as String?) ?? 'vocab_recall',
            assisted: fields['assisted'] == true,
            slowed: fields['slowed'] == true,
            reviewedAtMs: atMs,
            synced: true,
          ),
        );
      }
      for (final entry in byCard.entries) {
        if (!isCurrent() || session.uid != uid) break;
        if (await repository.mergeRemoteLogs(
          cardId: entry.key,
          remoteLogs: entry.value,
        )) {
          pulled += entry.value.length;
        }
      }

      final remoteHabits = await _fetchCollection(uid, 'habitDays');
      for (final fields in remoteHabits) {
        if (!isCurrent() || session.uid != uid) break;
        final day = fields['localDay'] as String?;
        if (day == null || day.isEmpty) continue;
        await repository.mergeRemoteHabitDay(
          DailyHabitActivity(
            localDay: day,
            listeningSeconds: (fields['listeningSeconds'] as int?) ?? 0,
            reviewsDone: (fields['reviewsDone'] as int?) ?? 0,
            articlesDone: (fields['articlesDone'] as int?) ?? 0,
            goalMinutes: (fields['goalMinutes'] as int?) ?? 5,
            updatedAtMs: (fields['updatedAtMs'] as int?) ?? 0,
          ),
        );
      }
      return (pushed: pushed, pulled: pulled, available: true);
    } catch (_) {
      return (pushed: pushed, pulled: pulled, available: false);
    }
  }

  Future<void> _createDocIdempotent(
    String uid,
    List<String> collectionPath,
    String documentId,
    Map<String, dynamic> data,
  ) async {
    final fields = <String, dynamic>{
      for (final e in data.entries) e.key: _toFirestoreValue(e.value),
    };
    final res = await http.send(
      'POST',
      endpoint.firestore(collectionPath, {'documentId': documentId}),
      authorization: () async => 'Bearer ${await session.tokenFor(uid)}',
      contentType: 'application/json',
      bytes: utf8.encode(jsonEncode({'fields': fields})),
    );
    if (res.statusCode == 409) return;
    await http.requireSuccess(res);
  }

  Future<void> _patchDoc(
    String uid,
    List<String> path,
    Map<String, dynamic> data,
  ) async {
    final fields = <String, dynamic>{
      for (final e in data.entries) e.key: _toFirestoreValue(e.value),
    };
    final res = await http.send(
      'PATCH',
      endpoint.firestore(path),
      authorization: () async => 'Bearer ${await session.tokenFor(uid)}',
      contentType: 'application/json',
      bytes: utf8.encode(jsonEncode({'fields': fields})),
    );
    await http.requireSuccess(res);
  }

  Future<List<Map<String, Object?>>> _fetchCollection(
    String uid,
    String collection,
  ) async {
    final res = await http.send(
      'GET',
      endpoint.firestore(['users', uid, collection], {'pageSize': '100'}),
      authorization: () async => 'Bearer ${await session.tokenFor(uid)}',
    );
    await http.requireSuccess(res);
    final json = await http.json(res);
    final docs = json['documents'];
    if (docs is! List) return const [];
    final out = <Map<String, Object?>>[];
    for (final doc in docs) {
      if (doc is Map && doc['fields'] is Map) {
        out.add({
          for (final entry in (doc['fields'] as Map).entries)
            if (entry.key is String)
              entry.key as String: _fromFirestoreValue(entry.value),
        });
      }
    }
    return out;
  }

  Map<String, dynamic> _toFirestoreValue(Object? value) {
    if (value is bool) return {'booleanValue': value};
    if (value is int) return {'integerValue': value.toString()};
    if (value is String) return {'stringValue': value};
    return {'stringValue': value?.toString() ?? ''};
  }

  Object? _fromFirestoreValue(Object? raw) {
    if (raw is! Map) return null;
    if (raw.containsKey('stringValue')) return raw['stringValue'];
    if (raw.containsKey('booleanValue')) return raw['booleanValue'];
    if (raw.containsKey('integerValue')) {
      return int.tryParse(raw['integerValue'].toString());
    }
    return null;
  }
}

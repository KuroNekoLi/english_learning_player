import 'dart:convert';

import '../../../core/sync/sync_contracts.dart';
import '../../../core/sync/sync_delta_event.dart';
import '../../../core/firebase/firebase_http.dart';
import 'firebase_documents.dart';

/// REST reader for the journal collection dedicated to one entity scope.
final class FirebaseSyncDeltaTransport {
  const FirebaseSyncDeltaTransport(this._documents);

  final FirebaseDocuments _documents;

  Future<List<SyncDeltaEvent>> listChanges(
    String cloudOwnerUid,
    SyncDeltaScope scope, {
    SyncDeltaPosition? after,
    int pageSize = 100,
  }) async {
    scope.validate();
    if (cloudOwnerUid != scope.cloudOwnerUid ||
        pageSize < 1 ||
        pageSize > 1000) {
      throw ArgumentError('Invalid sync delta query scope or page size.');
    }
    return _runQuery(cloudOwnerUid, scope, after: after, pageSize: pageSize);
  }

  Future<SyncDeltaPosition?> latestPosition(
    String cloudOwnerUid,
    SyncDeltaScope scope,
  ) async {
    scope.validate();
    if (cloudOwnerUid != scope.cloudOwnerUid) {
      throw ArgumentError('Invalid sync delta query owner.');
    }
    final events = await _runQuery(
      cloudOwnerUid,
      scope,
      pageSize: 1,
      descending: true,
    );
    return events.isEmpty ? null : events.single.position;
  }

  Future<List<SyncDeltaEvent>> _runQuery(
    String cloudOwnerUid,
    SyncDeltaScope scope, {
    SyncDeltaPosition? after,
    required int pageSize,
    bool descending = false,
  }) async {
    final session = _documents.session;
    final caller = session.uid;
    if (caller == null || session.cloudUid != cloudOwnerUid) {
      throw const SyncFailure(
        SyncFailureKind.unauthenticated,
        'account_changed',
      );
    }

    final endpoint = _documents.endpoint.firestore(const []);
    final parent = [
      ...endpoint.pathSegments.skip(1),
      'users',
      cloudOwnerUid,
      'syncChanges',
      scope.entityScope,
    ].join('/');
    final uri = endpoint.replace(
      pathSegments: [
        ...endpoint.pathSegments,
        'users',
        cloudOwnerUid,
        'syncChanges',
        scope.entityScope,
        'events:runQuery',
      ],
    );
    final structuredQuery = <String, Object>{
      'from': const [
        {'collectionId': 'events'},
      ],
      'orderBy': [
        {
          'field': {'fieldPath': 'createdAt'},
          'direction': descending ? 'DESCENDING' : 'ASCENDING',
        },
        {
          'field': {'fieldPath': '__name__'},
          'direction': descending ? 'DESCENDING' : 'ASCENDING',
        },
      ],
      'limit': pageSize,
      if (after != null)
        'startAt': {
          'values': [
            {'timestampValue': after.createdAt},
            {'referenceValue': after.documentName},
          ],
          'before': false,
        },
    };
    final response = await _documents.http.send(
      'POST',
      uri,
      authorization: () async => 'Bearer ${await session.tokenFor(caller)}',
      contentType: 'application/json',
      bytes: FirebaseHttp.encode({
        'parent': parent,
        'structuredQuery': structuredQuery,
      }),
    );
    await _documents.http.requireSuccess(response);
    final decoded = jsonDecode(
      await utf8.decoder.bind(_documents.http.read(response)).join(),
    );
    if (decoded is! List) {
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'invalid_firebase_response',
      );
    }
    final events = <SyncDeltaEvent>[];
    for (final result in decoded) {
      if (result is! Map<String, dynamic> || result['document'] == null) {
        continue;
      }
      final document = result['document'];
      if (document is! Map<String, dynamic>) {
        throw const SyncFailure(
          SyncFailureKind.invalidData,
          'invalid_firebase_response',
        );
      }
      events.add(_decodeDocument(document, scope));
    }
    return List.unmodifiable(events);
  }

  static SyncDeltaEvent _decodeDocument(
    Map<String, dynamic> document,
    SyncDeltaScope scope,
  ) {
    final fields = document['fields'];
    final name = document['name'];
    if (fields is! Map<String, dynamic> || name is! String || name.isEmpty) {
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'invalid_firebase_response',
      );
    }
    String required(String key) {
      final field = fields[key];
      if (field is! Map<String, dynamic>) {
        throw const SyncFailure(
          SyncFailureKind.invalidData,
          'invalid_firebase_response',
        );
      }
      final value = field['stringValue'];
      if (value is! String || value.isEmpty) {
        throw const SyncFailure(
          SyncFailureKind.invalidData,
          'invalid_firebase_response',
        );
      }
      return value;
    }

    final protocolField = fields['protocolVersion'];
    final protocolVersion = protocolField is Map<String, dynamic>
        ? int.tryParse('${protocolField['integerValue']}')
        : null;
    final ownerId = required('ownerId');
    final entityScope = required('entityScope');
    final operation = required('operation');
    final createdField = fields['createdAt'];
    final createdAt = createdField is Map<String, dynamic>
        ? createdField['timestampValue']
        : null;
    final eventNameSegments = name.split('/');
    final journalPath =
        '/documents/users/$ownerId/syncChanges/$entityScope/events/';
    if (ownerId != scope.cloudOwnerUid ||
        entityScope != scope.entityScope ||
        protocolVersion != scope.protocolVersion ||
        !const {'create', 'update', 'delete'}.contains(operation) ||
        createdAt is! String ||
        eventNameSegments.length < 6 ||
        eventNameSegments[eventNameSegments.length - 2] != 'events' ||
        !name.contains(journalPath)) {
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'invalid_firebase_response',
      );
    }
    final sourceUpdateTime = fields['sourceUpdateTime'];
    final rawSourceUpdateTime = sourceUpdateTime is Map<String, dynamic>
        ? sourceUpdateTime['stringValue']
        : null;
    final material = fields['materialId'];
    final materialId = material is Map<String, dynamic>
        ? material['stringValue']
        : null;
    return SyncDeltaEvent(
      eventId: required('eventId'),
      entityScope: entityScope,
      entityId: required('entityId'),
      operation: operation,
      position: SyncDeltaPosition(createdAt: createdAt, documentName: name),
      documentName: name,
      materialId: materialId is String ? materialId : null,
      sourceUpdateTime: rawSourceUpdateTime is String
          ? rawSourceUpdateTime
          : null,
    );
  }
}

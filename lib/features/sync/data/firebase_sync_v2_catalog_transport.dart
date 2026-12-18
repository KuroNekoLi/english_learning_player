import 'dart:convert';

import '../../../core/firebase/firebase_http.dart';
import '../../../core/sync/sync_contracts.dart';
import 'firebase_documents.dart';
import '../domain/sync_v2_catalog_event.dart';

final class FirebaseSyncV2CatalogTransport {
  const FirebaseSyncV2CatalogTransport(this.documents);

  final FirebaseDocuments documents;

  Future<List<SyncV2CatalogEvent>> listAfter(
    String uid, {
    required int revision,
    required int throughRevision,
    int limit = 500,
    bool wordBank = false,
  }) async {
    final session = documents.session;
    final caller = session.uid;
    if (uid.isEmpty ||
        session.cloudUid != uid ||
        caller == null ||
        revision < 0 ||
        throughRevision <= revision ||
        limit < 1 ||
        limit > 1000) {
      throw const SyncFailure(
        SyncFailureKind.unauthenticated,
        'account_changed',
      );
    }
    final query = {
      'structuredQuery': {
        'from': const [
          {'collectionId': 'items'},
        ],
        'where': {
          'compositeFilter': {
            'op': 'AND',
            'filters': [
              {
                'fieldFilter': {
                  'field': {'fieldPath': 'sequence'},
                  'op': 'GREATER_THAN',
                  'value': {'integerValue': '$revision'},
                },
              },
              {
                'fieldFilter': {
                  'field': {'fieldPath': 'sequence'},
                  'op': 'LESS_THAN_OR_EQUAL',
                  'value': {'integerValue': '$throughRevision'},
                },
              },
            ],
          },
        },
        'orderBy': const [
          {
            'field': {'fieldPath': 'sequence'},
            'direction': 'ASCENDING',
          },
        ],
        'limit': limit,
      },
    };
    final (decoded, response) = await queryEventDocuments(
      uid,
      parent: [
        'users',
        uid,
        'syncV2',
        wordBank ? 'wordBankEvents' : 'catalogEvents',
      ],
      body: query,
    );
    final result = <SyncV2CatalogEvent>[];
    for (final item in decoded) {
      if (item is! Map<String, dynamic> || item['document'] == null) continue;
      final document = item['document'];
      if (document is! Map<String, dynamic> ||
          document['fields'] is! Map<String, dynamic> ||
          document['name'] is! String) {
        _invalid();
      }
      final Map<String, Object?> fields;
      try {
        fields = FirebaseDocuments.decodeStructuredFields(
          document['fields'] as Map<String, dynamic>,
        );
      } on SyncFailure catch (error) {
        if (error.kind != SyncFailureKind.invalidData) rethrow;
        // A malformed Firestore value belongs to this event's validation
        // boundary, so the existing validated snapshot recovery can handle it.
        _invalid();
      }
      final name = document['name'] as String;
      final eventId = name.split('/').last;
      final epoch = fields['epoch'];
      final sequence = fields['sequence'];
      final scope = fields['entityScope'];
      final entityId = fields['entityId'];
      final operation = fields['operation'];
      final payload = fields['payload'];
      if (fields['protocolVersion'] != 2 ||
          epoch is! int ||
          epoch < 1 ||
          sequence is! int ||
          sequence <= revision ||
          sequence > throughRevision ||
          scope is! String ||
          !(wordBank
              ? const {'wordBank', 'wordContexts'}.contains(scope)
              : const {
                  'materials',
                  'library',
                  'subtitles',
                  'learning',
                  'standaloneSubtitles',
                }.contains(scope)) ||
          entityId is! String ||
          entityId.isEmpty ||
          operation is! String ||
          !const {'upsert', 'delete'}.contains(operation) ||
          payload is! Map<String, Object?> ||
          payload['scope'] != scope ||
          payload['id'] != entityId ||
          payload['operation'] != operation) {
        _invalid();
      }
      result.add(
        SyncV2CatalogEvent(
          eventId: eventId,
          epoch: epoch,
          sequence: sequence,
          scope: scope,
          entityId: entityId,
          operation: operation,
          payload: payload,
        ),
      );
    }
    result.sort((left, right) => left.sequence.compareTo(right.sequence));
    if (result.isNotEmpty && result.first.sequence != revision + 1) _gap();
    for (var index = 1; index < result.length; index++) {
      if (result[index].sequence != result[index - 1].sequence + 1) _gap();
    }
    response.trace?.documentCount(result.length);
    return List.unmodifiable(result);
  }

  /// Shared bounded journal query using the existing authenticated request path.
  /// Only exact V2/V3 owner journal parents are permitted.
  Future<(List<dynamic>, FirebaseResponse)> queryEventDocuments(
    String uid, {
    required List<String> parent,
    required Map<String, Object?> body,
  }) async {
    final session = documents.session, caller = session.uid;
    final isPlatform =
        parent.length == 4 &&
        parent[0] == 'platformCatalog' &&
        parent[1] == 'v1' &&
        parent[2] == 'syncV3' &&
        parent[3] == 'catalogState';
    final isOwner =
        parent.length == 4 &&
        parent[0] == 'users' &&
        parent[1] == uid &&
        ((parent[2] == 'syncV2' &&
                const [
                  'catalogEvents',
                  'wordBankEvents',
                ].contains(parent[3])) ||
            (parent[2] == 'syncV3' &&
                const [
                  'catalogState',
                  'progressState',
                  'wordBankState',
                ].contains(parent[3])));
    if (uid.isEmpty ||
        session.cloudUid != uid ||
        caller == null ||
        (!isPlatform && !isOwner)) {
      throw const SyncFailure(
        SyncFailureKind.unauthenticated,
        'account_changed',
      );
    }
    final query = body['structuredQuery'];
    if (query is! Map ||
        query['limit'] is! int ||
        (query['limit'] as int) < 1 ||
        (query['limit'] as int) > (parent[2] == 'syncV3' ? 100 : 1000)) {
      _invalid();
    }
    final root = documents.endpoint.firestore(const []);
    final uri = root.replace(
      pathSegments: [
        ...root.pathSegments,
        ...parent.take(parent.length - 1),
        '${parent.last}:runQuery',
      ],
    );
    final response = await documents.http.send(
      'POST',
      uri,
      authorization: () async => 'Bearer ${await session.tokenFor(caller)}',
      contentType: 'application/json',
      bytes: FirebaseHttp.encode(body),
    );
    await documents.http.requireSuccess(response);
    final decoded = jsonDecode(
      await utf8.decoder.bind(documents.http.read(response)).join(),
    );
    if (decoded is! List) _invalid();
    if (session.uid != caller || session.cloudUid != uid) {
      throw const SyncFailure(
        SyncFailureKind.unauthenticated,
        'account_changed',
      );
    }
    return (decoded, response);
  }

  static Never _gap() => throw const SyncFailure(
    SyncFailureKind.transient,
    'sync_v2_sequence_gap',
  );

  static Never _invalid() => throw const SyncFailure(
    SyncFailureKind.invalidData,
    'invalid_sync_v2_catalog_event',
  );
}

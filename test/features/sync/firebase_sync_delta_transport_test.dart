import 'dart:convert';

import 'package:english_learning_player/core/firebase/firebase_endpoint.dart';
import 'package:english_learning_player/core/sync/sync_delta_event.dart';
import 'package:english_learning_player/core/sync/sync_identity.dart';
import 'package:english_learning_player/features/auth/data/firebase_identity_session.dart';
import 'package:english_learning_player/features/sync/data/firebase_documents.dart';
import 'package:english_learning_player/features/sync/data/firebase_sync_delta_transport.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const scope = SyncDeltaScope(
    projectId: 'demo-english-learning-player',
    localUid: 'reader-local',
    cloudOwnerUid: 'owner',
    entityScope: 'materials',
  );
  final endpoint = FirebaseEndpoint(
    project: 'demo-english-learning-player',
    bucket: 'demo-english-learning-player.appspot.com',
    apiKey: 'demo-key',
    emulatorHost: '127.0.0.1',
  );

  test(
    'queries the owner scoped journal with stable timestamp/name cursor',
    () async {
      final http = _ResponseHttp(_result('owner', 'materials'));
      final transport = FirebaseSyncDeltaTransport(
        FirebaseDocuments(endpoint, _Session(), http),
      );
      const after = SyncDeltaPosition(
        createdAt: '2026-12-04T00:00:00.123456789Z',
        documentName: 'projects/demo-english-learning-player/databases/(default)/documents/users/owner/syncChanges/materials/events/a',
      );

      final events = await transport.listChanges('owner', scope, after: after);

      expect(events.single.eventId, 'source-event');
      expect(events.single.position.documentName, contains('/events/event-a'));
      expect(http.method, 'POST');
      expect(http.uri!.pathSegments.last, 'materials:runQuery');
      expect(
        http.uri!.path,
        endsWith('/users/owner/syncChanges/materials:runQuery'),
      );
      expect(http.authorization, 'Bearer fake-id-token');
      expect(http.requestBody!.containsKey('parent'), isFalse);
      final query =
          http.requestBody!['structuredQuery'] as Map<String, dynamic>;
      expect(query['limit'], 100);
      expect(query['orderBy'], hasLength(2));
      expect((query['startAt'] as Map<String, dynamic>)['values'], [
        {'timestampValue': after.createdAt},
        {'referenceValue': after.documentName},
      ]);
    },
  );

  test('rejects an event from a different owner or entity scope', () async {
    final http = _ResponseHttp(_result('different-owner', 'materials'));
    final transport = FirebaseSyncDeltaTransport(
      FirebaseDocuments(endpoint, _Session(), http),
    );
    await expectLater(
      transport.listChanges('owner', scope),
      throwsA(isA<Exception>()),
    );
  });

  test('does not query a cursor for another active cloud identity', () async {
    final http = _ResponseHttp('[]');
    final session = _Session(cloudUid: 'other-owner');
    final transport = FirebaseSyncDeltaTransport(
      FirebaseDocuments(endpoint, session, http),
    );
    await expectLater(
      transport.listChanges('owner', scope),
      throwsA(isA<Exception>()),
    );
    expect(http.uri, isNull);
  });
}

String _result(String owner, String entityScope) => jsonEncode([
  {
    'document': {
      'name':
          'projects/demo-english-learning-player/databases/(default)/documents/users/owner/syncChanges/$entityScope/events/event-a',
      'fields': {
        'protocolVersion': {'integerValue': '1'},
        'ownerId': {'stringValue': owner},
        'eventId': {'stringValue': 'source-event'},
        'entityScope': {'stringValue': entityScope},
        'entityId': {'stringValue': 'material-1'},
        'operation': {'stringValue': 'update'},
        'sourcePath': {'stringValue': 'users/owner/materials/material-1'},
        'sourceUpdateTime': {'stringValue': '2026-12-04T00:00:00.000Z'},
        'materialId': {'stringValue': 'material-1'},
        'createdAt': {'timestampValue': '2026-12-04T00:00:01.123456789Z'},
      },
    },
  },
  {'done': true},
]);

final class _Session implements FirebaseIdentitySession {
  _Session({this.cloudUid = 'owner'});
  @override
  final String cloudUid;
  @override
  String get uid => 'reader-local';
  @override
  bool get isReadOnly => true;
  @override
  Future<SyncIdentity?> currentIdentity() async =>
      const SyncIdentity('reader-local');
  @override
  Future<String> tokenFor(String expectedUid) async => 'fake-id-token';
}

final class _ResponseHttp extends FirebaseHttp {
  _ResponseHttp(this.responseBody) : super.platform();
  final String responseBody;
  String? method;
  Uri? uri;
  String? authorization;
  Map<String, dynamic>? requestBody;

  @override
  Future<FirebaseResponse> send(
    String method,
    Uri uri, {
    Future<String> Function()? authorization,
    String? contentType,
    Map<String, String> headers = const {},
    List<int>? bytes,
    Stream<List<int>>? body,
    int? length,
  }) async {
    this.method = method;
    this.uri = uri;
    this.authorization = await authorization?.call();
    requestBody = bytes == null
        ? null
        : jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    return FirebaseResponse(200, Stream.value(utf8.encode(responseBody)));
  }

  @override
  void close() {}
}

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:english_learning_player/features/sync/data/firebase_sync_v3_transport.dart';
import 'package:english_learning_player/features/sync/domain/sync_v3.dart';
import 'package:english_learning_player/features/sync/domain/account_snapshot.dart';

import 'package:english_learning_player/core/firebase/firebase_endpoint.dart';
import 'package:english_learning_player/core/sync/sync_contracts.dart';
import 'package:english_learning_player/features/auth/data/firebase_identity_session.dart';
import 'package:english_learning_player/features/sync/data/firebase_documents.dart';
import 'package:english_learning_player/features/sync/data/firebase_sync_state_transport.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final endpoint = FirebaseEndpoint(
    project: 'demo-sync-state-test',
    bucket: 'demo-sync-state-test.appspot.com',
    apiKey: 'demo-key',
    emulatorHost: '127.0.0.1',
  );

  test(
    'fetch reads one Sync State document and validates independent scopes',
    () async {
      final http = _Http(_document());
      final transport = FirebaseSyncStateTransport(
        FirebaseDocuments(endpoint, _Session(), http),
      );

      final state = await transport.fetch('owner');

      expect(http.method, 'GET');
      expect(http.uri!.path, endsWith('/users/owner/syncV2/state'));
      expect(state.catalogRevision, 8);
      expect(state.progressRevision, 21);
      expect(state.wordBankRevision, 4);
      expect(state.catalogReady, isTrue);
      expect(state.progressReady, isFalse);
      final fields =
          (jsonDecode(_document()) as Map<String, dynamic>)['fields']
              as Map<String, dynamic>;
      fields['wordBankRevision'] = {'integerValue': '0'};
      fields['wordBankV2Revision'] = {'integerValue': '9'};
      fields['wordBankReady'] = {'booleanValue': true};
      final updated = await FirebaseSyncStateTransport(
        FirebaseDocuments(
          endpoint,
          _Session(),
          _Http(jsonEncode({'fields': fields})),
        ),
      ).fetch('owner');
      expect(updated.wordBankRevision, 9);
      expect(updated.wordBankReady, isTrue);
    },
  );

  test(
    'missing state and changed account are not treated as empty revisions',
    () async {
      final absent = FirebaseSyncStateTransport(
        FirebaseDocuments(endpoint, _Session(), _Http('', statusCode: 404)),
      );
      await expectLater(
        absent.fetch('owner'),
        throwsA(
          isA<SyncFailure>().having(
            (error) => error.code,
            'code',
            'sync_state_not_ready',
          ),
        ),
      );
      final wrongSession = _Session(cloudUid: 'other');
      final wrong = FirebaseSyncStateTransport(
        FirebaseDocuments(endpoint, wrongSession, _Http('{}')),
      );
      await expectLater(wrong.fetch('owner'), throwsA(isA<SyncFailure>()));
    },
  );
  test('V3 REST query uses bounded document name range and rejects gaps', () async {
    final state = SyncV3State.fromDocument(
      SyncV3Domain.catalog,
      _v3State('catalog', 2, 3),
    );
    final fields = {
      'protocolVersion': 3,
      'domain': 'catalog',
      'generation': 2,
      'sequence': 2,
      'entityScope': 'materials',
      'entityId': 'lesson',
      'operation': 'delete',
      'payload': {'scope': 'materials', 'id': 'lesson', 'record': null},
    };
    String body(int sequence, {String domain = 'catalog'}) => jsonEncode([
      {
        'document': {
          'name':
              'projects/demo-sync-state-test/databases/(default)/documents/users/owner/syncV3/catalogState/events/${syncV3EventId(2, sequence)}',
          'fields': _fields({
            ...fields,
            'sequence': sequence,
            'domain': domain,
          }),
        },
      },
    ]);
    FirebaseSyncV3Transport transport(_Http http) => FirebaseSyncV3Transport(
      documents: FirebaseDocuments(endpoint, _Session(), http),
      uid: 'owner',
      checkConsent: () async {},
    );
    final http = _Http(body(2));
    expect(
      (await transport(http).events(state, 1, limit: 1)).single.sequence,
      2,
    );
    expect(http.uri!.path, endsWith('/syncV3/catalogState:runQuery'));
    final q =
        (jsonDecode(utf8.decode(http.requestBytes!)) as Map)['structuredQuery']
            as Map;
    expect(q['orderBy'][0]['field']['fieldPath'], '__name__');
    expect(
      q['startAt']['values'][0]['referenceValue'],
      endsWith('/g2-e0000000000000002'),
    );
    expect(
      q['endAt']['values'][0]['referenceValue'],
      endsWith('/g2-e0000000000000002'),
    );
    await expectLater(
      transport(_Http(body(3))).events(state, 1, limit: 1),
      throwsA(isA<SyncFailure>()),
    );
    await expectLater(
      transport(_Http(body(2, domain: 'progress'))).events(state, 1, limit: 1),
      throwsA(isA<SyncFailure>()),
    );
  });
  test('V3 Catalog bootstrap verifies partition and state readback', () async {
    final state = _v3State('catalog', 2, 3),
        remote = SyncV3State.fromDocument(SyncV3Domain.catalog, state);
    final part = {
      'protocolVersion': 3,
      'domain': 'catalog',
      'generation': 2,
      'partitionCount': 1,
      'index': 0,
      'snapshot': {
        'schemaVersion': 1,
        'epoch': 2,
        'revision': 3,
        'highWater': 3,
        'folders': [],
        'materials': [],
        'standaloneSubtitles': [],
        'tombstones': [],
      },
    };
    FirebaseSyncV3Transport transport(_Http http) => FirebaseSyncV3Transport(
      documents: FirebaseDocuments(endpoint, _Session(), http),
      uid: 'owner',
      checkConsent: () async {},
    );
    final snap = await transport(
      _Http(_structured(part), responses: [_structured(state)]),
    ).baseline(remote);
    expect(snap.cursor, (generation: 2, revision: 3));
    expect((snap.payload as AccountSnapshot).materials, isEmpty);
    await expectLater(
      transport(
        _Http(
          _structured(part),
          responses: [_structured(_v3State('catalog', 2, 4))],
        ),
      ).baseline(remote),
      throwsA(isA<SyncFailure>()),
    );
  });
  test('V3 Word baseline digest and generation validation', () async {
    final id = 'f' * 32, state = _v3State('wordBank', 4, 2);
    final chunk = <String, Object?>{
      'entries': [
        {
          'id': 'example',
          'record': {
            'opId': 'a' * 32,
            'ownerId': 'owner',
            'payload': '',
            'revision': 1,
            'savedAtMs': 1,
            'schemaVersion': 1,
            'word': 'example',
          },
          'scope': 'wordBank',
        },
      ],
      'generation': id,
      'index': 0,
      'ownerId': 'owner',
      'protocolVersion': 3,
      'revision': 1,
      'schemaVersion': 1,
      'syncGeneration': 4,
    };
    final manifest = {
      'protocolVersion': 3,
      'schemaVersion': 1,
      'ownerId': 'owner',
      'syncGeneration': 4,
      'generation': id,
      'revision': 1,
      'chunkCount': 1,
      'entryCount': 1,
      'digest': sha256.convert(utf8.encode(jsonEncode([chunk]))).toString(),
    };
    final remote = SyncV3State.fromDocument(SyncV3Domain.wordBank, state);
    FirebaseSyncV3Transport transport(Map<String, Object?> m) =>
        FirebaseSyncV3Transport(
          documents: FirebaseDocuments(
            endpoint,
            _Session(),
            _Http(
              _structured(m),
              responses: [_structured(chunk), _structured(state)],
            ),
          ),
          uid: 'owner',
          checkConsent: () async {},
        );
    final baseline = await transport(manifest).baseline(remote);
    expect(baseline.cursor, (generation: 4, revision: 1));
    expect((baseline.payload as List).length, 1);
    await expectLater(
      transport({...manifest, 'digest': '0' * 64}).baseline(remote),
      throwsA(isA<SyncFailure>()),
    );
  });
}

Map<String, Object?> _v3State(String domain, int generation, int revision) => {
  'protocolVersion': 3,
  'domain': domain,
  'generation': generation,
  'revision': revision,
  'retentionFloor': 0,
  'snapshotGeneration': generation,
  'ready': true,
  if (domain == 'catalog') 'partitionCount': 1,
  if (domain == 'wordBank') ...{'baselineId': 'f' * 32, 'baselineRevision': 1},
};
Map<String, Object?> _fields(Map<String, Object?> data) =>
    data.map((k, v) => MapEntry(k, _value(v)));
Map<String, Object?> _value(Object? v) => switch (v) {
  null => {'nullValue': null},
  bool() => {'booleanValue': v},
  int() => {'integerValue': '$v'},
  String() => {'stringValue': v},
  Map<String, Object?>() => {
    'mapValue': {'fields': _fields(v)},
  },
  List() => {
    'arrayValue': {'values': v.map(_value).toList()},
  },
  _ => throw StateError('Unsupported fixture'),
};
String _structured(Map<String, Object?> data) =>
    jsonEncode({'fields': _fields(data)});

String _document() => jsonEncode({
  'name': 'projects/demo-sync-state-test/databases/(default)/documents/users/owner/syncV2/state',
  'fields': {
    'epoch': {'integerValue': '2'},
    'catalogRevision': {'integerValue': '8'},
    'progressRevision': {'integerValue': '21'},
    'wordBankRevision': {'integerValue': '4'},
    'catalogReady': {'booleanValue': true},
    'progressReady': {'booleanValue': false},
  },
});

final class _Session implements FirebaseIdentitySession {
  _Session({this.cloudUid = 'owner'});

  @override
  final String cloudUid;
  @override
  String get uid => 'reader';
  @override
  bool get isReadOnly => true;
  @override
  Future<SyncIdentity?> currentIdentity() async => const SyncIdentity('reader');
  @override
  Future<String> tokenFor(String expectedUid) async => 'fake-token';
}

final class _Http extends FirebaseHttp {
  _Http(this.body, {this.statusCode = 200, this.responses = const []})
    : super.platform();
  final List<String> responses;
  int sent = 0;
  List<int>? requestBytes;
  final String body;
  final int statusCode;
  String? method;
  Uri? uri;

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
    requestBytes = bytes;
    await authorization?.call();
    return FirebaseResponse(
      statusCode,
      Stream.value(utf8.encode(sent++ == 0 ? this.body : responses[sent - 2])),
    );
  }

  @override
  void close() {}
}

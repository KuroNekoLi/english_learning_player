import 'dart:convert';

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
}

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
  _Http(this.body, {this.statusCode = 200}) : super.platform();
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
    await authorization?.call();
    return FirebaseResponse(statusCode, Stream.value(utf8.encode(this.body)));
  }

  @override
  void close() {}
}

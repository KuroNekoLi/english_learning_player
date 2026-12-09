import 'dart:convert';

import 'package:english_learning_player/core/firebase/firebase_endpoint.dart';
import 'package:english_learning_player/core/sync/sync_contracts.dart';
import 'package:english_learning_player/features/auth/data/firebase_identity_session.dart';
import 'package:english_learning_player/features/sync/data/firebase_account_snapshot_transport.dart';
import 'package:english_learning_player/features/sync/data/firebase_documents.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('structured values preserve server timestamp precision and reject malformed timestamps', () {
    const stamp = '2026-12-09T06:00:00.123456789Z';
    expect(
      FirebaseDocuments.decodeStructuredFields({
        'createdAt': {'timestampValue': stamp},
      })['createdAt'],
      stamp,
    );
    expect(
      () => FirebaseDocuments.decodeStructuredFields({
        'createdAt': {'timestampValue': 'invalid'},
      }),
      throwsA(
        isA<SyncFailure>().having(
          (e) => e.code,
          'code',
          'invalid_firebase_value',
        ),
      ),
    );
  });

  final endpoint = FirebaseEndpoint(
    project: 'demo-snapshot-test',
    bucket: 'demo-snapshot-test.appspot.com',
    apiKey: 'test-key',
    emulatorHost: '127.0.0.1',
  );

  test('fetch decodes one owner-scoped Firestore snapshot document', () async {
    final http = _ResponseHttp(jsonEncode(_firestoreDocument()));
    final documents = FirebaseDocuments(endpoint, _Session(), http);
    final transport = FirestoreAccountSnapshotTransport(
      documents: documents,
      session: _Session(),
    );

    final snapshot = await transport.fetch('owner');

    expect(http.method, 'GET');
    expect(http.uri!.path, endsWith('/users/owner/snapshots/catalog'));
    expect(snapshot.epoch, 3);
    expect(snapshot.highWater, 91);
    expect(snapshot.materials.single['sourceFileName'], '原始音訊.m4a');
    expect(snapshot.materials.single['folderIds'], ['folder-a']);
    expect(snapshot.materials.single['learningManifest'], isNull);
  });

  test('rejects unavailable snapshot and account identity mismatch', () async {
    final missingHttp = _ResponseHttp('', statusCode: 404);
    final missing = FirestoreAccountSnapshotTransport(
      documents: FirebaseDocuments(endpoint, _Session(), missingHttp),
      session: _Session(),
    );
    await expectLater(
      missing.fetch('owner'),
      throwsA(
        isA<SyncFailure>().having(
          (error) => error.code,
          'code',
          'account_snapshot_not_ready',
        ),
      ),
    );

    final wrongSession = _Session(cloudUid: 'another-owner');
    final wrong = FirestoreAccountSnapshotTransport(
      documents: FirebaseDocuments(endpoint, wrongSession, _ResponseHttp('{}')),
      session: wrongSession,
    );
    await expectLater(wrong.fetch('owner'), throwsA(isA<SyncFailure>()));
  });
}

Map<String, Object?> _firestoreDocument() => {
  'name': 'projects/demo-snapshot-test/databases/(default)/documents/users/owner/snapshots/catalog',
  'fields': {
    'schemaVersion': {'integerValue': '1'},
    'epoch': {'integerValue': '3'},
    'revision': {'integerValue': '91'},
    'highWater': {'integerValue': '91'},
    'folders': {
      'arrayValue': {
        'values': [
          {
            'mapValue': {
              'fields': {
                'id': {'stringValue': 'folder-a'},
                'name': {'stringValue': 'News'},
                'parentId': {'nullValue': null},
              },
            },
          },
        ],
      },
    },
    'materials': {
      'arrayValue': {
        'values': [
          {
            'mapValue': {
              'fields': {
                'id': {'stringValue': 'material-a'},
                'displayName': {'stringValue': 'News Lesson'},
                'sourceFileName': {'stringValue': '原始音訊.m4a'},
                'assetId': {'stringValue': 'asset-a'},
                'sha256': {'stringValue': 'a' * 64},
                'byteLength': {'integerValue': '2048'},
                'mediaType': {'stringValue': 'audio/mp4'},
                'revision': {'integerValue': '4'},
                'folderIds': {
                  'arrayValue': {
                    'values': [
                      {'stringValue': 'folder-a'},
                    ],
                  },
                },
                'subtitleTracks': {'arrayValue': {}},
                'learningManifest': {'nullValue': null},
              },
            },
          },
        ],
      },
    },
    'standaloneSubtitles': {'arrayValue': {}},
    'tombstones': {'arrayValue': {}},
  },
};

final class _Session implements FirebaseIdentitySession {
  _Session({this.cloudUid = 'owner'});

  @override
  final String cloudUid;

  @override
  String get uid => 'local-reader';

  @override
  bool get isReadOnly => true;

  @override
  Future<SyncIdentity?> currentIdentity() async =>
      const SyncIdentity('local-reader');

  @override
  Future<String> tokenFor(String expectedUid) async => 'fake-token';
}

final class _ResponseHttp extends FirebaseHttp {
  _ResponseHttp(this.body, {this.statusCode = 200}) : super.platform();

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

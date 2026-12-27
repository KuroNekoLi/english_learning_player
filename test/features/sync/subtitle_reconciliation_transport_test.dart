import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:english_learning_player/core/firebase/firebase_endpoint.dart';
import 'package:english_learning_player/core/sync/sync_contracts.dart';
import 'package:english_learning_player/features/auth/data/firebase_identity_session.dart';
import 'package:english_learning_player/features/library/domain/reconciliation_sidecars.dart';
import 'package:english_learning_player/features/library/domain/material_repository.dart';
import 'package:english_learning_player/features/subtitles/domain/srt_parser.dart';
import 'package:english_learning_player/features/subtitles/domain/subtitle_models.dart';
import 'package:english_learning_player/features/sync/data/firebase_documents.dart';
import 'package:english_learning_player/features/sync/data/firebase_storage_objects.dart';
import 'package:english_learning_player/features/sync/data/firebase_subtitle_sync.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../fakes/fake_cloud_sync.dart';

const owner = 'owner', target = 'target';
SubtitleTrack track(String text, {String language = 'en', int offset = 0}) {
  final bytes = utf8.encode('1\n00:00:00,000 --> 00:00:01,000\n$text');
  return SubtitleTrack(
    id: 'track-$language',
    ownerId: owner,
    materialId: 'alias',
    languageTag: language,
    sourceName: 'fixture.srt',
    originalBytes: bytes,
    revision: 1,
    offsetMs: offset,
    selectionMode: SubtitleSelectionMode.manual,
    isSelected: true,
    cues: const SrtParser().parse(bytes).cues,
  );
}

String pathFor(SubtitleTrack t) =>
    'users/$owner/subtitles/$target/${sha256.convert(t.originalBytes)}';
Map<String, dynamic> manifest(SubtitleTrack t) {
  final values = <String, Object>{
    'schemaVersion': 1,
    'ownerId': owner,
    'materialId': target,
    'languageTag': t.languageTag,
    'sha256': sha256.convert(t.originalBytes).toString(),
    'byteLength': t.originalBytes.length,
    'revision': t.revision,
    'offsetMs': t.offsetMs,
    'storagePath': pathFor(t),
    'cueProjection': 'original',
  };
  return {
    'fields': values.map(
      (k, v) =>
          MapEntry(k, v is int ? {'integerValue': '$v'} : {'stringValue': v}),
    ),
  };
}

void main() {
  late _Http http;
  late FirebaseSubtitleSync sync;
  setUp(() {
    http = _Http();
    final endpoint = FirebaseEndpoint(
      project: 'demo-sidecar',
      apiKey: 'demo',
      bucket: 'demo-sidecar.appspot.com',
      emulatorHost: '127.0.0.1',
    );
    final session = _Session();
    sync = FirebaseSubtitleSync(
      uid: owner,
      documents: FirebaseDocuments(endpoint, session, http),
      objects: FirebaseStorageObjects(endpoint, session, http),
      repository: _Cache(),
      consent: FakeSyncConsentProvider(),
    );
  });
  test(
    'missing slot uses create-only commit and reads verified bytes',
    () async {
      final en = track('Hello'), zh = track('Translation', language: 'zh');
      http.add(en, selected: true);
      http.add(zh);
      final evidence = ReconciliationSidecars([en, zh], null);
      expect(await sync.reconcileTracks(target, evidence), true);
      expect(http.commits, 1);
      expect(http.slots.keys, unorderedEquals(['en', 'zh']));
      expect(await sync.reconcileTracks(target, evidence), true);
      expect(http.commits, 1);
    },
  );
  test(
    'publisher BCP47 mixed-case language tags are normalized on read',
    () async {
      final en = track('Hello'), zh = track('中文', language: 'zh-TW');
      http.add(en, selected: true);
      http.add(zh, selected: true);
      final snapshot = await sync.readVerifiedSnapshot(target);
      expect(
        snapshot?.tracks.map((t) => t.languageTag),
        unorderedEquals(['en', 'zh-tw']),
      );
      expect(snapshot?.tracks, hasLength(2));
      expect(http.commits, 0);
      http.slots['zh']!['fields']['languageTag'] = {'stringValue': 'zh-TW!'};
      await expectLater(
        sync.readVerifiedSnapshot(target),
        throwsA(isA<SyncFailure>()),
      );
    },
  );

  test('different text or timing is not overwritten', () async {
    http.add(track('Cloud'), selected: true);
    expect(
      await sync.reconcileTracks(
        target,
        ReconciliationSidecars([track('Local')], null),
      ),
      false,
    );
    expect(
      await sync.reconcileTracks(
        target,
        ReconciliationSidecars([track('Cloud', offset: 200)], null),
      ),
      false,
    );
    expect(http.commits, 0);
  });
  test('existing learning blocks adding a missing slot', () async {
    final en = track('Hello');
    http.add(en);
    http.hasLearning = true;
    expect(
      await sync.reconcileTracks(target, ReconciliationSidecars([en], null)),
      false,
    );
    expect(http.commits, 0);
  });
  test('racing creation cannot overwrite winner', () async {
    final en = track('Hello');
    http.add(en);
    http.race = true;
    await expectLater(
      sync.reconcileTracks(target, ReconciliationSidecars([en], null)),
      throwsA(
        isA<SyncFailure>().having(
          (e) => e.kind,
          'kind',
          SyncFailureKind.transient,
        ),
      ),
    );
    expect(http.commits, 1);
    expect(http.slots, isEmpty);
  });
}

final class _Session implements FirebaseIdentitySession {
  @override
  String get uid => owner;
  @override
  String get cloudUid => owner;
  @override
  bool get isReadOnly => false;
  @override
  Future<SyncIdentity?> currentIdentity() async => const SyncIdentity(owner);
  @override
  Future<String> tokenFor(String expectedUid) async => expectedUid;
}

final class _Cache implements CloudSubtitleCacheRepository {
  @override
  Future<List<SubtitleTrack>> listSubtitleTracks(String materialId) async => [];
  @override
  Future<SubtitleTrack> saveDownloadedSubtitleTrack(
    SubtitleTrack track,
  ) async => throw StateError('unexpected local write');
}

final class _Http extends FirebaseHttp {
  _Http() : super.platform();
  final slots = <String, Map<String, dynamic>>{};
  final objects = <String, List<int>>{};
  bool hasLearning = false, race = false;
  int commits = 0;
  void add(SubtitleTrack t, {bool selected = false}) {
    objects[pathFor(t)] = t.originalBytes;
    if (selected) slots[reconciliationLanguage(t)] = manifest(t);
  }

  FirebaseResponse response(int status, Object data) =>
      FirebaseResponse(status, Stream.value(utf8.encode(jsonEncode(data))));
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
    if (method == 'GET' && uri.path.endsWith('/subtitleTracks')) {
      return response(200, {'documents': slots.values.toList()});
    }
    if (method == 'GET' && uri.path.endsWith('/learningDocuments/current')) {
      return response(
        hasLearning ? 200 : 404,
        hasLearning
            ? {
                'fields': {
                  'schemaVersion': {'integerValue': '1'},
                },
              }
            : {},
      );
    }
    if (method == 'GET' && uri.pathSegments.contains('o')) {
      final key = uri.pathSegments.last;
      final data = objects[key]!;
      if (uri.queryParameters['alt'] == 'media') {
        return FirebaseResponse(200, Stream.value(data));
      }
      return response(200, {
        'name': key,
        'contentType': 'application/x-subrip',
        'size': '${data.length}',
      });
    }
    if (method == 'POST' && uri.path.endsWith('documents:commit')) {
      commits++;
      final writes = (jsonDecode(utf8.decode(bytes!)) as Map)['writes'] as List;
      for (final write in writes) {
        expect(write['currentDocument'], {'exists': false});
      }
      if (race) {
        return response(409, {
          'error': {'status': 'ALREADY_EXISTS'},
        });
      }
      for (final write in writes) {
        final update = Map<String, dynamic>.from(write['update'] as Map);
        final slot = (update['name'] as String).split('/').last;
        expect(slots.containsKey(slot), false);
        slots[slot] = update;
      }
      return response(200, {});
    }
    throw StateError('Unexpected request: $method ${uri.path}');
  }

  @override
  void close() {}
}

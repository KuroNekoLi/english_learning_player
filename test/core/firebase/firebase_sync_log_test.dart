import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:english_learning_player/core/firebase/firebase_sync_log.dart';
import 'package:english_learning_player/core/firebase/firebase_http.dart';

void main() {
  group('FirebaseSyncLog request diagnostics', () {
    test('extracts only a safe Firebase service error enum', () {
      expect(
        safeFirebaseServiceErrorCode(
          utf8.encode(
            jsonEncode({
              'error': {
                'status': 'INVALID_ARGUMENT',
                'message': 'private account detail',
              },
            }),
          ),
        ),
        'INVALID_ARGUMENT',
      );
      expect(
        safeFirebaseServiceErrorCode(
          utf8.encode(
            jsonEncode({
              'error': {'status': 'private-account-detail'},
            }),
          ),
        ),
        isNull,
      );
    });

    test('classifies Firestore document collections separately', () {
      final cases = {
        '/v1/projects/p/databases/(default)/documents/users/u/materials':
            'firestore_materials',
        '/v1/projects/p/databases/(default)/documents/users/u/materials/m':
            'firestore_materials',
        '/v1/projects/p/databases/(default)/documents/users/u/libraryChanges/m':
            'firestore_library_changes',
        '/v1/projects/p/databases/(default)/documents/users/u/materials/m/subtitleTracks/t':
            'firestore_subtitle_tracks',
        '/v1/projects/p/databases/(default)/documents/users/u/materials/m/subtitleTracks':
            'firestore_subtitle_tracks',
        '/v1/projects/p/databases/(default)/documents/users/u/materials/m/learningDocuments/current':
            'firestore_learning_documents',
        '/v1/projects/p/databases/(default)/documents/users/u/materials/m/progress/current':
            'firestore_playback_progress',
        '/v1/projects/p/databases/(default)/documents/users/u/progress/m':
            'firestore_playback_progress',
        '/v1/projects/p/databases/(default)/documents/users/u/standaloneSubtitles/s':
            'firestore_standalone_subtitles',
        '/v1/projects/p/databases/(default)/documents/users/u/wordBank/w':
            'firestore_word_bank',
        '/v1/projects/p/databases/(default)/documents/users/u/wordContexts/c':
            'firestore_word_contexts',
        '/v1/projects/p/databases/(default)/documents/users/u/syncState/current':
            'firestore_sync_state',
        '/v1/projects/p/databases/(default)/documents/users/u/snapshots/catalog':
            'firestore_account_snapshot',
      };

      for (final entry in cases.entries) {
        final trace = FirebaseSyncLog.request(
          'GET',
          Uri.https('firestore.googleapis.com', entry.key),
        );
        expect(trace.category, entry.value, reason: entry.key);
      }
    });

    test('only excludes the expected 404 request from failure totals', () {
      final stats = FirebaseSyncRunStats();
      final trace = FirebaseHttpTrace(
        requestId: 'test-request',
        runId: 'test-run',
        trigger: 'automatic',
        method: 'GET',
        category: 'firestore_playback_progress',
        requestBytes: 0,
        stats: stats,
      );
      final unexpected404 = FirebaseHttpTrace(
        requestId: 'other-request',
        runId: 'test-run',
        trigger: 'automatic',
        method: 'GET',
        category: 'firestore_playback_progress',
        requestBytes: 0,
        stats: stats,
      );
      final messages = <String>[];
      final previousDebugPrint = debugPrint;
      debugPrint = (message, {wrapWidth}) {
        if (message != null) messages.add(message);
      };
      addTearDown(() => debugPrint = previousDebugPrint);

      trace.headers(404);
      unexpected404.headers(404);
      trace.expectedDocumentNotFound();
      stats.log('test-run', 'automatic');

      final total = messages.singleWhere(
        (line) => line.contains('ELP_SYNC_TOTAL'),
      );
      expect(total, contains('missingDocuments=1'));
      expect(total, contains('failures=1'));
    });

    test('classifies journal queries by their scope', () {
      final trace = FirebaseSyncLog.request(
        'POST',
        Uri.https(
          'firestore.googleapis.com',
          '/v1/projects/p/databases/(default)/documents/users/u/'
              'syncChanges/progress:runQuery',
        ),
        bytes: const [],
      );

      expect(trace.category, 'firestore_journal_progress');
    });

    test('classifies Firebase Storage media and learning objects', () {
      final cases = {
        'users/u/subtitles/hash.srt': 'subtitle_blob',
        'users/u/standaloneSubtitles/file.srt': 'standalone_subtitle_blob',
        'users/u/assets/hash.m4a': 'audio_video_blob',
        'users/u/learning/material.json': 'learning_blob',
      };

      for (final entry in cases.entries) {
        final trace = FirebaseSyncLog.request(
          'GET',
          Uri.https('firebasestorage.googleapis.com', '/v0/b/project/o', {
            'name': entry.key,
          }),
        );
        expect(trace.category, entry.value, reason: entry.key);
      }
    });

    test(
      'correlates journal HTTP logs and counts POST query as a pull',
      () async {
        final messages = <String>[];
        final previousDebugPrint = debugPrint;
        debugPrint = (message, {wrapWidth}) {
          if (message != null) messages.add(message);
        };
        addTearDown(() => debugPrint = previousDebugPrint);

        await FirebaseSyncLog.run('automatic', () async {
          final trace = FirebaseSyncLog.request(
            'POST',
            Uri.https(
              'firestore.googleapis.com',
              '/v1/projects/p/databases/(default)/documents/users/'
                  'private-account-id/syncChanges/progress:runQuery',
            ),
            bytes: const [1],
          );
          trace.headers(200);
          trace.documentCount(1);
          await trace.count(Stream.value(const [1, 2])).drain<void>();
        });

        final runId = RegExp(r'run=([^ ]+)')
            .firstMatch(messages.first)
            ?.group(1);
        expect(runId, isNotNull);
        expect(messages, everyElement(contains('run=$runId')));
        expect(messages.join('\n'), isNot(contains('private-account-id')));
        expect(
          messages.join('\n'),
          contains('category=firestore_journal_progress'),
        );
        expect(messages.join('\n'), contains('readRequests=1'));
        expect(messages.join('\n'), contains('writeRequests=0'));
      },
    );

    test('reports a successful partial run when a request failed', () async {
      final messages = <String>[];
      final previousDebugPrint = debugPrint;
      debugPrint = (message, {wrapWidth}) {
        if (message != null) messages.add(message);
      };
      addTearDown(() => debugPrint = previousDebugPrint);

      await FirebaseSyncLog.run('automatic', () async {
        final trace = FirebaseSyncLog.request(
          'POST',
          Uri.https('us-central1-project.cloudfunctions.net', '/progress'),
          bytes: const [1],
        );
        trace.headers(400);
      });

      expect(
        messages.singleWhere((line) => line.contains('ELP_SYNC_RUN finish')),
        contains('result=partial'),
      );
    });
  });
}

import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../../core/audio/audio_engine.dart';
import '../../../core/content/content_ref.dart';
import '../../../core/firebase/firebase_endpoint.dart';
import '../domain/word_occurrence.dart';

typedef VocabularyPage = ({
  List<({String title, WordOccurrence occurrence})> entries,
  String? nextCursor,
});
typedef VocabularySegment = ({String english, List<String> translations});

final class VocabularyRemote {
  VocabularyRemote(this.endpoint, this.http, this.token, this.checkConsent);
  final FirebaseEndpoint endpoint;
  final FirebaseHttp http;
  final Future<String> Function() token;
  final Future<void> Function() checkConsent;

  Future<Map<String, dynamic>> _call(Uri uri, Map<String, Object?> data) async {
    await checkConsent();
    final response = await http.send(
      'POST',
      uri,
      authorization: () async {
        await checkConsent();
        final value = await token();
        await checkConsent();
        return 'Bearer $value';
      },
      contentType: 'application/json',
      bytes: FirebaseHttp.encode({'data': data}),
    );
    await http.requireSuccess(response);
    final result = (await http.json(response))['result'];
    await checkConsent();
    if (result is! Map<String, dynamic>) {
      throw const FormatException('Invalid vocabulary result');
    }
    return result;
  }

  Future<VocabularyPage> search(
    String word,
    ContentScope scope,
    String ownerId, {
    String? cursor,
  }) async {
    final result = await _call(endpoint.vocabularySearchFunction, {
      'word': word,
      'scope': scope.name,
      'cursor': ?cursor,
    });
    final groups = result['matches'], next = result['nextCursor'];
    if (groups is! List ||
        groups.length > 6 ||
        (next != null &&
            (next is! String ||
                !RegExp(r'^[a-f0-9]{64}-[0-9]{4}$').hasMatch(next)))) {
      throw const FormatException('Invalid vocabulary page');
    }
    final entries = <({String title, WordOccurrence occurrence})>[];
    final keys = <Object>{};
    for (final group in groups) {
      final ref = group['content'] as Map<String, dynamic>;
      if (ref['scope'] != scope.name ||
          ref['ownerId'] != (scope == ContentScope.platform ? null : ownerId)) {
        throw const FormatException('Foreign vocabulary scope');
      }
      final content = scope == ContentScope.platform
          ? ContentRef.platform(
              materialId: ref['materialId'] as String,
              releaseId: ref['releaseId'] as String,
            )
          : ContentRef.private(
              ownerId: ownerId,
              materialId: ref['materialId'] as String,
              releaseId: ref['releaseId'] as String,
            );
      final title = group['title'] as String, postings = group['postings'];
      if (title.trim().isEmpty ||
          title.length > 1024 ||
          postings is! List ||
          postings.length > 50) {
        throw const FormatException('Invalid vocabulary group');
      }
      for (final p in postings) {
        final occurrence = WordOccurrence(
          lemma: word,
          content: content,
          transcriptSha256: group['transcriptSha256'] as String,
          segmentId: p['segmentId'] as String,
          startMs: p['startMs'] as int,
          endMs: p['endMs'] as int,
        );
        if (keys.add(occurrence.key)) {
          entries.add((title: title, occurrence: occurrence));
        }
      }
    }
    return (
      entries: List<({String title, WordOccurrence occurrence})>.unmodifiable(
        entries,
      ),
      nextCursor: next as String?,
    );
  }

  Future<MediaSource> openAudio(WordOccurrence occurrence) async {
    final r = occurrence.content;
    final result = await _call(endpoint.vocabularyAudioFunction, {
      'content': {
        'scope': r.scope.name,
        'ownerId': r.ownerId,
        'materialId': r.materialId,
        'releaseId': r.releaseId,
      },
      'transcriptSha256': occurrence.transcriptSha256,
      'segmentId': occurrence.segmentId,
    });
    final url = Uri.tryParse(result['url'] as String? ?? '');
    final digest = result['audioSha256'], expires = result['expiresAtMs'];
    final now = DateTime.now().millisecondsSinceEpoch;
    if (url == null ||
        url.scheme != 'https' ||
        url.userInfo.isNotEmpty ||
        !(url.host == 'storage.googleapis.com' ||
            url.host.endsWith('.storage.googleapis.com')) ||
        !RegExp(r'^[1-9][0-9]{0,29}$')
            .hasMatch(url.queryParameters['generation'] ?? '') ||
        digest is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest) ||
        url.pathSegments.lastOrNull != digest ||
        expires is! int ||
        expires <= now ||
        result['startMs'] != occurrence.startMs ||
        result['endMs'] != occurrence.endMs ||
        !['audio/mp4', 'audio/mpeg'].contains(result['mediaType'])) {
      throw const FormatException('Invalid scoped audio authorization');
    }
    final identity = sha256.convert(
      utf8.encode(
        jsonEncode([
          r.scope.name,
          r.ownerId,
          r.materialId,
          r.releaseId,
          digest,
        ]),
      ),
    );
    return MediaSource(materialId: 'vnext:$identity', uri: url);
  }

  Future<VocabularySegment> readSegment(WordOccurrence occurrence) async {
    final r = occurrence.content;
    final result = await _call(endpoint.vocabularySegmentFunction, {
      'content': {
        'scope': r.scope.name,
        'ownerId': r.ownerId,
        'materialId': r.materialId,
        'releaseId': r.releaseId,
      },
      'transcriptSha256': occurrence.transcriptSha256,
      'segmentId': occurrence.segmentId,
    });
    final english = result['english'], translations = result['translations'];
    if (english is! String ||
        english.trim().isEmpty ||
        english.length > 8192 ||
        translations is! List ||
        translations.any((v) => v is! String) ||
        translations.join('\n').length > 8192 ||
        result['startMs'] != occurrence.startMs ||
        result['endMs'] != occurrence.endMs) {
      throw const FormatException('Invalid vocabulary segment');
    }
    return (
      english: english,
      translations: List<String>.unmodifiable(translations.cast<String>()),
    );
  }
}

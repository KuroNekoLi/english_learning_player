import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/firebase/firebase_endpoint.dart';
import '../../auth/data/firebase_identity_session.dart';
import '../../sync/data/firebase_sync_session_native.dart'
    if (dart.library.js_interop) '../../sync/data/firebase_sync_session_web.dart'
    as platform;
import '../../auth/firebase_session_controller.dart';

final publicShowcaseClientProvider = Provider<PublicShowcaseClient?>((ref) {
  final session = platform.watchSyncSession(ref);
  final endpoint = ref.watch(platform.firebaseMediaEndpointProvider);
  if (session?.uid != null || endpoint == null) return null;
  return PublicShowcaseClient(endpoint, ref.watch(firebaseHttpProvider));
});

class NewsTeaser {
  const NewsTeaser({
    required this.materialId,
    required this.title,
    required this.standfirst,
    required this.publisher,
    required this.category,
    required this.duration,
    required this.issuedAt,
    this.wpm,
  });

  final String materialId;
  final String title;
  final String standfirst;
  final String publisher;
  final String category;
  final String duration;
  final DateTime? issuedAt;
  final int? wpm;

  static NewsTeaser? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['materialId'];
    final title = raw['title'];
    if (id is! String || id.isEmpty || title is! String || title.isEmpty) {
      return null;
    }
    return NewsTeaser(
      materialId: id,
      title: title,
      standfirst: raw['standfirst'] is String ? raw['standfirst'] as String : '',
      publisher: raw['publisher'] is String ? raw['publisher'] as String : '',
      category: raw['category'] is String ? raw['category'] as String : '新聞',
      duration: raw['duration'] is String ? raw['duration'] as String : '',
      issuedAt: raw['issuedAt'] is String
          ? DateTime.tryParse(raw['issuedAt'] as String)?.toUtc()
          : null,
      wpm: raw['wpm'] is int ? raw['wpm'] as int : null,
    );
  }
}

class PublicShowcaseResponse {
  const PublicShowcaseResponse({required this.rows, required this.teasers});
  final List<Map<String, dynamic>> rows;
  final List<NewsTeaser> teasers;
}

class PublicShowcaseClient {
  PublicShowcaseClient(this.endpoint, this.http);
  final FirebaseEndpoint endpoint;
  final FirebaseHttp http;

  Future<Map<String, dynamic>> _call(Map<String, dynamic> data) async {
    final response = await http
        .send(
          'POST',
          endpoint.publicShowcaseFunction,
          contentType: 'application/json',
          bytes: FirebaseHttp.encode({'data': data}),
        )
        .timeout(const Duration(seconds: 10));
    await http.requireSuccess(response);
    final result = (await http.json(response))['result'];
    if (result is! Map<String, dynamic>) {
      throw const FormatException('Invalid public showcase response.');
    }
    return result;
  }

  Uri _validatedUri(Object? raw) {
    final uri = Uri.parse(raw as String);
    if (uri.scheme != 'https' ||
        uri.host != 'storage.googleapis.com' ||
        uri.userInfo.isNotEmpty) {
      throw const FormatException('Invalid signed showcase media URL.');
    }
    return uri;
  }

  Future<PublicShowcaseResponse> load() async {
    final result = await _call({'action': 'index'});
    final rows = List<Map<String, dynamic>>.from(
      result['rows'] as List? ?? const [],
    );
    final teasers = <NewsTeaser>[
      for (final item in (result['teasers'] as List? ?? const []))
        ?NewsTeaser.fromJson(item),
    ];
    return PublicShowcaseResponse(rows: rows, teasers: teasers);
  }

  Future<Uri> clip(String materialId, String editionId, int cue) async {
    final result = await _call({
      'action': 'clip',
      'materialId': materialId,
      'editionId': editionId,
      'cue': cue,
    });
    return _validatedUri(result['url']);
  }

  Future<Uri> audio(String materialId, String editionId) async {
    final result = await _call({
      'action': 'audio',
      'materialId': materialId,
      'editionId': editionId,
    });
    return _validatedUri(result['url']);
  }
}

final sharedNewsroomClientProvider = Provider<SharedNewsroomClient?>((ref) {
  final session = platform.watchSyncSession(ref);
  final endpoint = ref.watch(platform.firebaseMediaEndpointProvider);
  final uid = session?.uid;
  if (session == null || endpoint == null || uid == null) return null;
  return SharedNewsroomClient(
    endpoint,
    ref.watch(firebaseHttpProvider),
    session,
    uid,
  );
});

class SharedNewsroomClient {
  SharedNewsroomClient(this.endpoint, this.http, this.session, this.uid);
  final FirebaseEndpoint endpoint;
  final FirebaseHttp http;
  final FirebaseIdentitySession session;
  final String uid;

  Future<Map<String, dynamic>> _call(Map<String, dynamic> data) async {
    final response = await http
        .send(
          'POST',
          endpoint.sharedNewsroomFunction,
          authorization: () async => 'Bearer ${await session.tokenFor(uid)}',
          contentType: 'application/json',
          bytes: FirebaseHttp.encode({'data': data}),
        )
        .timeout(const Duration(seconds: 12));
    await http.requireSuccess(response);
    final result = (await http.json(response))['result'];
    if (session.uid != uid || result is! Map<String, dynamic>) {
      throw const FormatException('Shared edition account or result changed.');
    }
    return result;
  }

  List<DateTime> archiveDays = const [];
  final _dayByRevision = <String, String>{};

  Future<List<Map<String, dynamic>>> load({DateTime? day}) async {
    final date = day?.toIso8601String().split('T').first;
    final result = await _call({'action': 'index', 'date': ?date});
    final rows = List<Map<String, dynamic>>.from(result['rows'] as List);
    if (date == null) {
      archiveDays = [
        for (final d in List<String>.from(
          result['archiveDays'] as List? ?? const [],
        ))
          DateTime.parse('${d}T00:00:00Z'),
      ];
    } else {
      for (final row in rows) {
        _dayByRevision[row['editionId'] as String] = date;
      }
    }
    return rows;
  }

  Future<Uri> clip(String materialId, String editionId, int cue) async {
    final result = await _call({
      'action': 'clip',
      'materialId': materialId,
      'editionId': editionId,
      'cue': cue,
      'date': ?_dayByRevision[editionId],
    });
    final uri = Uri.parse(result['url'] as String);
    if (uri.scheme != 'https' ||
        uri.host != 'storage.googleapis.com' ||
        uri.userInfo.isNotEmpty) {
      throw const FormatException('Invalid signed edition media URL.');
    }
    return uri;
  }
}

import 'dart:convert';

import 'firebase_sync_log.dart';
import '../sync/sync_contracts.dart';
import 'firebase_http_native.dart'
    if (dart.library.js_interop) 'firebase_http_web.dart'
    as platform;

final class FirebaseResponse {
  const FirebaseResponse(this.statusCode, this.body, [this.trace]);
  final int statusCode;
  final Stream<List<int>> body;
  final FirebaseHttpTrace? trace;
}

abstract class FirebaseHttp {
  factory FirebaseHttp() => platform.createFirebaseHttp();
  FirebaseHttp.platform();

  Future<FirebaseResponse> send(
    String method,
    Uri uri, {
    Future<String> Function()? authorization,
    String? contentType,
    Map<String, String> headers = const {},
    List<int>? bytes,
    Stream<List<int>>? body,
    int? length,
  });

  Stream<List<int>> read(FirebaseResponse response) =>
      response.trace?.count(response.body) ?? response.body;

  Future<Map<String, dynamic>> json(FirebaseResponse response) async {
    try {
      final data = await utf8.decoder.bind(read(response)).join();
      final result = jsonDecode(data) as Map<String, dynamic>;
      final documents = result['documents'];
      if (documents is List) {
        response.trace?.documentCount(documents.length);
      } else if (result['name'] is String && result['fields'] is Map) {
        response.trace?.documentCount(1);
      }
      return result;
    } on FormatException {
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'invalid_firebase_response',
      );
    } on TypeError {
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'invalid_firebase_response',
      );
    }
  }

  Future<void> requireSuccess(FirebaseResponse response) async {
    final code = response.statusCode;
    if (code >= 200 && code < 300) return;
    final body = <int>[];
    await for (final chunk in read(response)) {
      if (body.length < 8192) {
        body.addAll(chunk.take(8192 - body.length));
      }
    }
    response.trace?.serviceErrorCode(safeFirebaseServiceErrorCode(body));
    throw SyncFailure(switch (code) {
      401 => SyncFailureKind.unauthenticated,
      403 => SyncFailureKind.permissionDenied,
      408 || 409 || 429 => SyncFailureKind.transient,
      >= 500 => SyncFailureKind.transient,
      _ => SyncFailureKind.invalidData,
    }, 'firebase_http_$code');
  }

  static List<int> encode(Object data) => utf8.encode(jsonEncode(data));

  void close();
}

/// Extracts only a fixed Firebase error enum from an error body. Never returns
/// server messages, paths, identifiers, or payload content to debug logs.
String? safeFirebaseServiceErrorCode(List<int> bytes) {
  const allowed = {
    'INVALID_ARGUMENT',
    'FAILED_PRECONDITION',
    'PERMISSION_DENIED',
    'UNAUTHENTICATED',
    'NOT_FOUND',
    'ALREADY_EXISTS',
    'RESOURCE_EXHAUSTED',
    'CANCELLED',
    'UNKNOWN',
    'INTERNAL',
    'UNAVAILABLE',
    'DEADLINE_EXCEEDED',
  };
  try {
    final decoded = jsonDecode(utf8.decode(bytes));
    final error = decoded is Map ? decoded['error'] : null;
    final status = error is Map ? error['status'] : null;
    return status is String && allowed.contains(status) ? status : null;
  } on FormatException {
    return null;
  }
}

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import '../../../core/sync/sync_contracts.dart';
import '../../auth/data/firebase_identity_session.dart';
import '../../../core/firebase/firebase_endpoint.dart';

final class FirebaseDocuments {
  const FirebaseDocuments(this.endpoint, this.session, this.http);

  final FirebaseEndpoint endpoint;
  final FirebaseIdentitySession session;
  final FirebaseHttp http;

  static Map<String, Object?> decodeStructuredFields(
    Map<String, dynamic> fields,
  ) => _fromStructuredFields(fields);

  Future<String> _authToken() async {
    final uid = session.uid;
    if (uid == null) {
      throw const SyncFailure(
        SyncFailureKind.unauthenticated,
        'firebase_sign_in_required',
      );
    }
    return session.tokenFor(uid);
  }

  Future<void> checkCollectionAccess(String uid, List<String> path) async {
    _requireOwner(uid, path);
    final response = await http.send(
      'GET',
      endpoint.firestore(path, {'pageSize': '1'}),
      authorization: () async => 'Bearer ${await _authToken()}',
    );
    await http.requireSuccess(response);
    // Decode the list envelope so diagnostics can report how many documents
    // this access preflight actually returned (the response body is counted
    // by FirebaseHttp.json as well).
    await http.json(response);
  }

  Future<List<Map<String, Object>>> listPlatformDocuments(
    List<String> path, {
    bool strict = false,
  }) => _listDocumentsInternal(path, strict: strict, requirePlatform: true);

  Future<List<Map<String, Object>>> listDocuments(
    String uid,
    List<String> path, {
    bool strict = false,
  }) {
    _requireOwner(uid, path);
    return _listDocumentsInternal(path, strict: strict, requirePlatform: false);
  }

  Future<List<Map<String, Object>>> _listDocumentsInternal(
    List<String> path, {
    required bool strict,
    required bool requirePlatform,
  }) async {
    if (requirePlatform) _requirePlatform(path);
    final records = <Map<String, Object>>[];
    final seenTokens = <String>{};
    String? page;
    do {
      final response = await http.send(
        'GET',
        endpoint.firestore(path, {'pageSize': '100', 'pageToken': ?page}),
        authorization: () async => 'Bearer ${await _authToken()}',
      );
      await http.requireSuccess(response);
      final json = await http.json(response);
      final documents = json['documents'];
      if (documents is List) {
        for (final document in documents) {
          if (document is Map<String, dynamic>) {
            records.add(_fromFields(document));
          } else if (strict) {
            throw const FormatException('Invalid Firestore list document');
          }
        }
      } else if (strict && documents != null) {
        throw const FormatException('Invalid Firestore list envelope');
      }
      page = json['nextPageToken'] as String?;
      if (strict &&
          page != null &&
          page.isNotEmpty &&
          seenTokens.contains(page)) {
        throw const FormatException('Repeated Firestore list page token');
      }
    } while (page != null && page.isNotEmpty && seenTokens.add(page));
    return records;
  }

  Future<Map<String, Object>?> readPlatformDocument(List<String> path) async {
    _requirePlatform(path);
    final response = await http.send(
      'GET',
      endpoint.firestore(path),
      authorization: () async => 'Bearer ${await _authToken()}',
    );
    if (response.statusCode == 404) {
      response.trace?.expectedDocumentNotFound();
      await http.read(response).drain<void>();
      return null;
    }
    await http.requireSuccess(response);
    final record = await http.json(response);
    return _fromFields(record);
  }

  Future<Map<String, Object?>?> readPlatformStructuredDocument(
    List<String> path,
  ) async {
    _requirePlatform(path);
    final response = await http.send(
      'GET',
      endpoint.firestore(path),
      authorization: () async => 'Bearer ${await _authToken()}',
    );
    if (response.statusCode == 404) {
      response.trace?.expectedDocumentNotFound();
      await http.read(response).drain<void>();
      return null;
    }
    await http.requireSuccess(response);
    final document = await http.json(response);
    final fields = document['fields'];
    if (fields is! Map<String, dynamic>) {
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'invalid_firebase_response',
      );
    }
    return _fromStructuredFields(fields);
  }

  Future<void> bootstrapUserSyncV3() async {
    final caller = session.uid;
    if (caller == null) {
      throw const SyncFailure(
        SyncFailureKind.unauthenticated,
        'firebase_sign_in_required',
      );
    }
    final response = await http.send(
      'POST',
      endpoint.bootstrapSyncV3Function,
      authorization: () async => 'Bearer ${await session.tokenFor(caller)}',
      contentType: 'application/json',
      bytes: FirebaseHttp.encode(const {'data': <String, Object?>{}}),
    );
    await http.requireSuccess(response);
    await http.read(response).drain<void>();
  }

  Future<Uint8List> readMaterialText({
    required String kind,
    required String materialId,
    required String sha256,
    String scope = 'platform',
  }) async {
    final caller = session.uid;
    if (caller == null) {
      throw const SyncFailure(
        SyncFailureKind.unauthenticated,
        'firebase_sign_in_required',
      );
    }
    final response = await http.send(
      'POST',
      endpoint.materialTextFunction,
      authorization: () async => 'Bearer ${await session.tokenFor(caller)}',
      contentType: 'application/json',
      bytes: FirebaseHttp.encode({
        'data': {
          'kind': kind,
          'materialId': materialId,
          'sha256': sha256,
          'scope': scope,
        },
      }),
    );
    await http.requireSuccess(response);
    final result = (await http.json(response))['result'];
    if (result is! Map || result['sha256'] != sha256) {
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'invalid_firebase_response',
      );
    }
    final rawBase64 = result['bytesBase64'];
    final rawText = result['text'];
    final Uint8List bytes;
    if (rawBase64 is String) {
      bytes = base64Decode(rawBase64);
    } else if (rawText is String) {
      bytes = Uint8List.fromList(utf8.encode(rawText));
    } else {
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'invalid_firebase_response',
      );
    }
    if (crypto.sha256.convert(bytes).toString() != sha256) {
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'cloud_asset_integrity_mismatch',
      );
    }
    return bytes;
  }

  Future<Map<String, Object>?> readDocument(
    String uid,
    List<String> path,
  ) async => (await readVersionedDocument(uid, path))?.fields;

  Future<({Map<String, Object> fields, String? updateTime})?>
  readVersionedDocument(String uid, List<String> path) async {
    _requireOwner(uid, path);
    final response = await http.send(
      'GET',
      endpoint.firestore(path),
      authorization: () async => 'Bearer ${await _authToken()}',
    );
    if (response.statusCode == 404) {
      response.trace?.expectedDocumentNotFound();
      await http.read(response).drain<void>();
      return null;
    }
    await http.requireSuccess(response);
    final record = await http.json(response);
    return (
      fields: _fromFields(record),
      updateTime: record['updateTime'] as String?,
    );
  }

  /// Reads nested Firestore values (including arrays and explicit nulls).
  /// Kept separate from the legacy flat decoder so existing repositories do
  /// not silently change their value contract.
  Future<Map<String, Object?>?> readStructuredDocument(
    String uid,
    List<String> path,
  ) async {
    _requireOwner(uid, path);
    final response = await http.send(
      'GET',
      endpoint.firestore(path),
      authorization: () async => 'Bearer ${await _authToken()}',
    );
    if (response.statusCode == 404) {
      response.trace?.expectedDocumentNotFound();
      await http.read(response).drain<void>();
      return null;
    }
    await http.requireSuccess(response);
    final document = await http.json(response);
    final fields = document['fields'];
    if (fields is! Map<String, dynamic>) {
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'invalid_firebase_response',
      );
    }
    return _fromStructuredFields(fields);
  }

  Future<void> writeDocument(
    String uid,
    List<String> path,
    Map<String, Object> record, {
    bool createOnly = false,
  }) async {
    _requireOwner(uid, path);
    final response = await http.send(
      'PATCH',
      endpoint.firestore(
        path,
        createOnly ? {'currentDocument.exists': 'false'} : null,
      ),
      authorization: () async => 'Bearer ${await _authToken()}',
      contentType: 'application/json',
      bytes: FirebaseHttp.encode({
        'fields': record.map((key, value) => MapEntry(key, _value(value))),
      }),
    );
    await http.requireSuccess(response);
    await http.read(response).drain<void>();
  }

  Future<Map<String, Object>> syncCategoryChange(
    String uid,
    Map<String, Object> change,
  ) async {
    _requireOwner(uid, ['users', uid, 'libraryChanges']);
    final response = await http.send(
      'POST',
      endpoint.categoryChangeFunction,
      authorization: () async => 'Bearer ${await _authToken()}',
      contentType: 'application/json',
      bytes: FirebaseHttp.encode({
        'data': {'change': change},
      }),
    );
    await http.requireSuccess(response);
    final result = (await http.json(response))['result'];
    if (result is! Map || result['canonical'] is! Map) {
      throw const FormatException('Invalid category sync response');
    }
    return Map<String, Object>.from(result['canonical'] as Map);
  }

  /// Replace one document only if it still matches the version read by the
  /// caller. A null version means the document must not exist.
  Future<void> writeVersionedDocument(
    String uid,
    List<String> path,
    Map<String, Object> record, {
    required String? updateTime,
  }) async {
    _requireOwner(uid, path);
    final root = endpoint.firestore(const []);
    final response = await http.send(
      'POST',
      root.replace(
        pathSegments: [
          ...root.pathSegments.take(root.pathSegments.length - 1),
          'documents:commit',
        ],
      ),
      authorization: () async => 'Bearer ${await _authToken()}',
      contentType: 'application/json',
      bytes: FirebaseHttp.encode({
        'writes': [
          {
            'update': {
              'name': [...root.pathSegments.skip(1), ...path].join('/'),
              'fields': record.map(
                (key, value) => MapEntry(key, _value(value)),
              ),
            },
            'currentDocument': updateTime == null
                ? {'exists': false}
                : {'updateTime': updateTime},
          },
        ],
      }),
    );
    if (response.statusCode == 400) {
      final error = (await http.json(response))['error'];
      final conflict = error is Map && error['status'] == 'FAILED_PRECONDITION';
      throw SyncFailure(
        conflict ? SyncFailureKind.transient : SyncFailureKind.invalidData,
        conflict ? 'library_write_conflict' : 'firebase_http_400',
      );
    }
    await http.requireSuccess(response);
    await http.read(response).drain<void>();
  }

  /// Create the material and its unique audio identity in one atomic commit.
  /// Every write has an exists:false precondition; a competing writer cannot
  /// overwrite the winner, and a failed commit creates neither document.
  Future<void> createDocuments(
    String uid,
    List<({List<String> path, Map<String, Object> record})> records,
  ) async {
    final root = endpoint.firestore(const []);
    for (final entry in records) {
      _requireOwner(uid, entry.path);
    }
    final response = await http.send(
      'POST',
      root.replace(
        pathSegments: [
          ...root.pathSegments.take(root.pathSegments.length - 1),
          'documents:commit',
        ],
      ),
      authorization: () async => 'Bearer ${await _authToken()}',
      contentType: 'application/json',
      bytes: FirebaseHttp.encode({
        'writes': records
            .map(
              (entry) => {
                'update': {
                  'name': [
                    ...root.pathSegments.skip(1),
                    ...entry.path,
                  ].join('/'),
                  'fields': entry.record.map(
                    (key, value) => MapEntry(key, _value(value)),
                  ),
                },
                'currentDocument': {'exists': false},
              },
            )
            .toList(),
      }),
    );
    if (response.statusCode == 400 ||
        response.statusCode == 409 ||
        response.statusCode == 412) {
      final error = (await http.json(response))['error'];
      final conflict =
          error is Map &&
          [
            'FAILED_PRECONDITION',
            'ALREADY_EXISTS',
            'ABORTED',
          ].contains(error['status']);
      throw SyncFailure(
        conflict ? SyncFailureKind.transient : SyncFailureKind.invalidData,
        conflict
            ? 'material_identity_write_conflict'
            : 'firebase_http_${response.statusCode}',
      );
    }
    await http.requireSuccess(response);
    await http.read(response).drain<void>();
  }

  Future<void> deleteVersionedDocument(
    String uid,
    List<String> path,
    String updateTime,
  ) async {
    _requireOwner(uid, path);
    final root = endpoint.firestore(const []);
    final response = await http.send(
      'POST',
      root.replace(
        pathSegments: [
          ...root.pathSegments.take(root.pathSegments.length - 1),
          'documents:commit',
        ],
      ),
      authorization: () async => 'Bearer ${await _authToken()}',
      contentType: 'application/json',
      bytes: FirebaseHttp.encode({
        'writes': [
          {
            'delete': [...root.pathSegments.skip(1), ...path].join('/'),
            'currentDocument': {'updateTime': updateTime},
          },
        ],
      }),
    );
    if (response.statusCode == 400) {
      final error = (await http.json(response))['error'];
      final conflict = error is Map && error['status'] == 'FAILED_PRECONDITION';
      throw SyncFailure(
        conflict ? SyncFailureKind.transient : SyncFailureKind.invalidData,
        conflict ? 'learning_delete_conflict' : 'firebase_http_400',
      );
    }
    await http.requireSuccess(response);
    await http.read(response).drain<void>();
  }

  static void _requirePlatform(List<String> path) {
    if (path.length < 3 ||
        path[0] != 'platformCatalog' ||
        path[1] != 'v1' ||
        path.any(
          (part) =>
              part.isEmpty || part == '.' || part == '..' || part.contains('/'),
        )) {
      throw const SyncFailure(
        SyncFailureKind.permissionDenied,
        'invalid_platform_path',
      );
    }
  }

  static void _requireOwner(String uid, List<String> path) {
    if (path.length < 3 ||
        path[0] != 'users' ||
        path[1] != uid ||
        path.any(
          (part) =>
              part.isEmpty || part == '.' || part == '..' || part.contains('/'),
        )) {
      throw const SyncFailure(
        SyncFailureKind.permissionDenied,
        'invalid_owner_path',
      );
    }
  }

  static Map<String, Object> _value(Object value) => switch (value) {
    String() => {'stringValue': value},
    int() => {'integerValue': value.toString()},
    bool() => {'booleanValue': value},
    _ => throw const SyncFailure(
      SyncFailureKind.invalidData,
      'unsupported_firestore_value',
    ),
  };

  static Map<String, Object> _fromFields(Map<String, dynamic> document) {
    final fields = document['fields'];
    if (fields is! Map<String, dynamic>) return const {};
    final record = <String, Object>{};
    for (final entry in fields.entries) {
      final field = entry.value;
      if (field is! Map<String, dynamic>) continue;
      final map = field['mapValue'];
      final value =
          field['stringValue'] ??
          int.tryParse('${field['integerValue']}') ??
          field['booleanValue'] ??
          (map is Map<String, dynamic> ? _fromFields(map) : null);
      if (value is String ||
          value is int ||
          value is bool ||
          value is Map<String, Object>) {
        record[entry.key] = value as Object;
      }
    }
    return record;
  }

  static Map<String, Object?> _fromStructuredFields(
    Map<String, dynamic> fields,
  ) => {
    for (final entry in fields.entries)
      entry.key: _fromStructuredValue(entry.value),
  };

  static Object? _fromStructuredValue(Object? encoded) {
    if (encoded is! Map<String, dynamic>) {
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'invalid_firebase_value',
      );
    }
    if (encoded.containsKey('stringValue')) return encoded['stringValue'];
    if (encoded.containsKey('integerValue')) {
      final parsed = int.tryParse('${encoded['integerValue']}');
      if (parsed == null) {
        throw const SyncFailure(
          SyncFailureKind.invalidData,
          'invalid_firebase_value',
        );
      }
      return parsed;
    }
    if (encoded.containsKey('doubleValue')) {
      final parsed = double.tryParse('${encoded['doubleValue']}');
      if (parsed == null || !parsed.isFinite) {
        throw const SyncFailure(
          SyncFailureKind.invalidData,
          'invalid_firebase_value',
        );
      }
      return parsed;
    }
    // Firestore event envelopes contain server-generated timestamps.
    // Preserve RFC3339 text, including nanoseconds, without truncating it
    // through Dart's microsecond-resolution DateTime representation.
    if (encoded.containsKey('timestampValue')) {
      final value = encoded['timestampValue'];
      if (value is String && DateTime.tryParse(value) != null) return value;
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'invalid_firebase_value',
      );
    }
    if (encoded.containsKey('booleanValue')) return encoded['booleanValue'];
    if (encoded.containsKey('nullValue')) return null;
    final map = encoded['mapValue'];
    if (map is Map<String, dynamic>) {
      final nested = map['fields'];
      if (nested == null) return <String, Object?>{};
      if (nested is Map<String, dynamic>) return _fromStructuredFields(nested);
    }
    final array = encoded['arrayValue'];
    if (array is Map<String, dynamic>) {
      final values = array['values'];
      if (values == null) return <Object?>[];
      if (values is List) return values.map(_fromStructuredValue).toList();
    }
    throw const SyncFailure(
      SyncFailureKind.invalidData,
      'invalid_firebase_value',
    );
  }
}

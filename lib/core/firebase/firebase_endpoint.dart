export 'firebase_http.dart';

final class FirebaseEndpoint {
  static const _authEmulatorPort = int.fromEnvironment(
    'ELP_FIREBASE_AUTH_EMULATOR_PORT',
    defaultValue: 9099,
  );
  static const _firestoreEmulatorPort = int.fromEnvironment(
    'ELP_FIREBASE_FIRESTORE_EMULATOR_PORT',
    defaultValue: 8080,
  );
  static const _functionsEmulatorPort = int.fromEnvironment(
    'ELP_FIREBASE_FUNCTIONS_EMULATOR_PORT',
    defaultValue: 5001,
  );
  static const _storageEmulatorPort = int.fromEnvironment(
    'ELP_FIREBASE_STORAGE_EMULATOR_PORT',
    defaultValue: 9199,
  );

  FirebaseEndpoint({
    required this.project,
    required this.apiKey,
    this.bucket,
    this.emulatorHost,
    this.progressRegion,
  }) {
    final demo = emulatorHost != null;
    if (!RegExp(r'^[a-z][a-z0-9-]+$').hasMatch(project) ||
        (bucket != null &&
            !RegExp(r'^[a-z0-9][a-z0-9.-]+$').hasMatch(bucket!)) ||
        apiKey.trim().isEmpty ||
        (progressRegion != null &&
            !RegExp(r'^[a-z]+-[a-z]+[0-9]+$').hasMatch(progressRegion!)) ||
        demo != project.startsWith('demo-') ||
        (demo &&
            (bucket != '$project.appspot.com' ||
                !_isLocalHost(emulatorHost!)))) {
      throw const FormatException('Invalid Firebase configuration.');
    }
  }

  static FirebaseEndpoint? fromEnvironment() {
    const project = String.fromEnvironment('ELP_FIREBASE_PROJECT');
    if (project.isEmpty) return null;
    const host = String.fromEnvironment('ELP_FIREBASE_EMULATOR_HOST');
    const key = String.fromEnvironment('ELP_FIREBASE_API_KEY');
    const bucket = String.fromEnvironment('ELP_FIREBASE_BUCKET');
    const region = String.fromEnvironment('ELP_FIREBASE_PROGRESS_REGION');
    return FirebaseEndpoint(
      project: project,
      bucket: host.isEmpty
          ? (bucket.isEmpty ? null : bucket)
          : '$project.appspot.com',
      apiKey: host.isEmpty ? key : 'demo-key',
      emulatorHost: host.isEmpty ? null : host,
      progressRegion: region.isEmpty ? 'us-central1' : region,
    );
  }

  final String project;
  final String? bucket;
  final String apiKey;
  final String? emulatorHost;
  final String? progressRegion;

  bool get isEmulator => emulatorHost != null;
  bool get isMediaSyncConfigured => bucket != null;

  Uri auth(String method) => _uri(
    'identitytoolkit.googleapis.com',
    _authEmulatorPort,
    [
      if (isEmulator) 'identitytoolkit.googleapis.com',
      'v1',
      'accounts:$method',
    ],
    {'key': apiKey},
  );

  Uri get refresh => _uri(
    'securetoken.googleapis.com',
    _authEmulatorPort,
    [if (isEmulator) 'securetoken.googleapis.com', 'v1', 'token'],
    {'key': apiKey},
  );

  Uri get progressFunction {
    final region = progressRegion;
    if (region == null) {
      throw StateError('The progress region is not configured.');
    }
    return _uri('$region-$project.cloudfunctions.net', _functionsEmulatorPort, [
      if (isEmulator) ...[project, region],
      'syncProgress',
    ], null);
  }

  Uri get categoryChangeFunction {
    final region = progressRegion ?? 'us-central1';
    return _uri('$region-$project.cloudfunctions.net', _functionsEmulatorPort, [
      if (isEmulator) ...[project, region],
      'syncCategoryChange',
    ], null);
  }

  Uri get readOnlyProvisionFunction {
    const function = 'provisionReadOnlyLogin';
    final region = progressRegion ?? 'us-central1';
    return _uri('$region-$project.cloudfunctions.net', _functionsEmulatorPort, [
      if (isEmulator) ...[project, region],
      function,
    ], null);
  }

  Uri get vocabularySearchFunction =>
      _vocabularyFunction('searchVocabularyVNext');
  Uri get vocabularySegmentFunction =>
      _vocabularyFunction('readVocabularySegmentVNext');
  Uri get vocabularyAudioFunction =>
      _vocabularyFunction('openVocabularyAudioVNext');

  Uri _vocabularyFunction(String name) {
    final region = progressRegion ?? 'us-central1';
    return _uri('$region-$project.cloudfunctions.net', _functionsEmulatorPort, [
      if (isEmulator) ...[project, region],
      name,
    ], null);
  }

  Uri get sharedNewsroomFunction => _vocabularyFunction('readSharedNewsroom');
  Uri get publicShowcaseFunction => _vocabularyFunction('readPublicShowcase');
  Uri get deleteUserAccountFunction =>
      _vocabularyFunction('deleteUserAccountData');

  Uri get mediaPlaybackFunction {
    final region = progressRegion ?? 'us-central1';
    return _uri('$region-$project.cloudfunctions.net', _functionsEmulatorPort, [
      if (isEmulator) ...[project, region],
      'openMaterialPlayback',
    ], null);
  }

  Uri get materialTextFunction {
    final region = progressRegion ?? 'us-central1';
    return _uri('$region-$project.cloudfunctions.net', _functionsEmulatorPort, [
      if (isEmulator) ...[project, region],
      'readMaterialText',
    ], null);
  }

  Uri get bootstrapSyncV3Function {
    final region = progressRegion ?? 'us-central1';
    return _uri('$region-$project.cloudfunctions.net', _functionsEmulatorPort, [
      if (isEmulator) ...[project, region],
      'bootstrapUserSyncV3',
    ], null);
  }

  Uri firestore(List<String> path, [Map<String, String>? query]) => _uri(
    'firestore.googleapis.com',
    _firestoreEmulatorPort,
    ['v1', 'projects', project, 'databases', '(default)', 'documents', ...path],
    query,
  );

  Uri storage({String? object, Map<String, String>? query}) {
    final storageBucket = bucket;
    if (storageBucket == null) {
      throw StateError('Firebase Storage is not configured.');
    }
    return _uri('firebasestorage.googleapis.com', _storageEmulatorPort, [
      'v0',
      'b',
      storageBucket,
      'o',
      ?object,
    ], query);
  }

  Uri _uri(
    String host,
    int port,
    List<String> path,
    Map<String, String>? query,
  ) => Uri(
    scheme: isEmulator ? 'http' : 'https',
    host: emulatorHost ?? host,
    port: isEmulator ? port : null,
    pathSegments: path,
    queryParameters: query,
  );

  static bool _isLocalHost(String host) {
    if (host == 'localhost') return true;
    final parts = host.split('.');
    if (parts.length != 4 ||
        parts.any((p) => !RegExp(r'^(0|[1-9][0-9]{0,2})$').hasMatch(p))) {
      return false;
    }
    final bytes = parts.map(int.parse).toList();
    if (bytes.any((byte) => byte > 255)) return false;
    final a = bytes[0];
    final b = bytes[1];
    return a == 127 ||
        a == 10 ||
        (a == 192 && b == 168) ||
        (a == 172 && b >= 16 && b <= 31);
  }
}

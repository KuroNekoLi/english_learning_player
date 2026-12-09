import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import 'firebase_read_budget.dart';

/// Debug-only, privacy-preserving tracing for Firebase synchronization.
final class FirebaseSyncLog {
  FirebaseSyncLog._();

  static const _runIdKey = #elpFirebaseSyncRunId;
  static const _triggerKey = #elpFirebaseSyncTrigger;
  static const _statsKey = #elpFirebaseSyncStats;
  static const _knownTriggers = {
    'startup',
    'automatic',
    'manual',
    'resume',
    'network_restored',
  };
  static const _collectionLabels = {
    'materials': 'materials',
    'libraryChanges': 'library_changes',
    'mediaAssets': 'media_asset_metadata',
    'subtitleTracks': 'subtitle_tracks',
    'standaloneSubtitles': 'standalone_subtitles',
    'learningDocuments': 'learning_documents',
    'progress': 'playback_progress',
    'wordBank': 'word_bank',
    'wordContexts': 'word_contexts',
    'syncChanges': 'change_journal',
    'syncState': 'sync_state',
    'snapshots': 'account_snapshot',
  };
  static const _journalScopeLabels = {
    'materials': 'materials',
    'subtitles': 'subtitles',
    'learning': 'learning',
    'progress': 'progress',
    'library': 'library',
    'standaloneSubtitles': 'standalone_subtitles',
    'wordBank': 'word_bank',
    'wordContexts': 'word_contexts',
  };

  static String? get runId => Zone.current[_runIdKey] as String?;
  static String get trigger =>
      Zone.current[_triggerKey] as String? ?? 'unknown';
  static FirebaseSyncRunStats? get _stats =>
      Zone.current[_statsKey] as FirebaseSyncRunStats?;

  static void markFailure() => _stats?.markFailure();

  static void event(
    String name,
    String category, {
    int? itemCount,
    int? byteCount,
    int? progressPercent,
  }) {
    if (!kDebugMode) return;
    debugPrint(
      'ELP_SYNC_EVENT run=${runId ?? "unscoped"} trigger=$trigger '
      'event=$name category=$category'
      '${itemCount == null ? "" : " items=$itemCount"}'
      '${byteCount == null ? "" : " bytes=$byteCount"}'
      '${progressPercent == null ? "" : " progressPercent=$progressPercent"}',
    );
  }

  static void progressEvent(
    String name, {
    String? reason,
    int? positionMs,
    int? count,
    int? revision,
  }) {
    if (!kDebugMode) return;
    final safeName = _safeDiagnosticToken(name);
    final safeReason = reason == null ? null : _safeDiagnosticToken(reason);
    debugPrint(
      'ELP_SYNC_PROGRESS run=${runId ?? "unscoped"} trigger=$trigger '
      'event=$safeName'
      '${safeReason == null ? "" : " reason=$safeReason"}'
      '${positionMs == null ? "" : " positionMs=$positionMs"}'
      '${count == null ? "" : " count=$count"}'
      '${revision == null ? "" : " revision=$revision"}',
    );
  }

  static Future<T> run<T>(String source, Future<T> Function() action) async {
    final id = const Uuid().v4().substring(0, 8);
    final trigger = _knownTriggers.contains(source) ? source : 'other';
    final watch = Stopwatch()..start();
    final stats = FirebaseSyncRunStats();
    if (kDebugMode) debugPrint('ELP_SYNC_RUN start run=$id trigger=$trigger');
    Object? failure;
    try {
      return await runZoned(
        action,
        zoneValues: {_runIdKey: id, _triggerKey: trigger, _statsKey: stats},
      );
    } catch (error) {
      failure = error;
      rethrow;
    } finally {
      watch.stop();
      if (kDebugMode) {
        debugPrint(
          'ELP_SYNC_RUN finish run=$id trigger=$trigger '
          'durationMs=${watch.elapsedMilliseconds} '
          'result=${failure != null || stats.failed
              ? "failed"
              : stats.hasFailures
              ? "partial"
              : "ok"}',
        );
        stats.log(id, trigger);
        final budget = FirebaseReadBudget.current;
        if (budget != null) {
          debugPrint(
            'ELP_SYNC_READ_BUDGET run=$id trigger=$trigger '
            'reservedReads=${budget.reservedReads} maxReads=${budget.maxReservedReads} '
            'requests=${budget.requests} maxRequests=${budget.maxRequests} '
            'exhausted=${budget.exhausted}',
          );
        }
      }
    }
  }

  static FirebaseHttpTrace request(
    String method,
    Uri uri, {
    List<int>? bytes,
    int? length,
    Stream<List<int>>? body,
  }) {
    FirebaseReadBudget.current?.reserve(method, uri, bytes);
    final category = _category(uri, bytes);
    final verb = method.toUpperCase();
    _stats?.request(category, verb, bytes?.length ?? length);
    return FirebaseHttpTrace(
      requestId: const Uuid().v4().substring(0, 8),
      runId: runId ?? 'unscoped',
      trigger: trigger,
      method: verb,
      category: category,
      requestBytes: bytes?.length ?? length ?? (body == null ? 0 : null),
      stats: _stats,
    );
  }

  static String _category(Uri uri, List<int>? bytes) {
    final segments = uri.pathSegments;
    final resource = uri.queryParameters['name'] ?? uri.pathSegments.join('/');
    if (uri.host.contains('storage.googleapis.com') ||
        uri.host.contains('firebasestorage.googleapis.com')) {
      if (resource.contains('/subtitles/')) {
        return resource.contains('/standalone-')
            ? 'standalone_subtitle_blob'
            : 'subtitle_blob';
      }
      if (resource.contains('/standaloneSubtitles/')) {
        return 'standalone_subtitle_blob';
      }
      if (resource.contains('/assets/')) return 'audio_video_blob';
      if (resource.contains('/learning/')) return 'learning_blob';
      return 'storage_object';
    }
    if (segments.any((part) => part.endsWith(':runQuery'))) {
      final querySegment = segments.firstWhere(
        (part) => part.endsWith(':runQuery'),
      );
      final syncChangesIndex = segments.indexOf('syncChanges');
      if (syncChangesIndex >= 0) {
        final scope = querySegment.substring(
          0,
          querySegment.indexOf(':runQuery'),
        );
        return 'firestore_journal_${_journalScopeLabels[scope] ?? "other"}';
      }
      final query = _safeQueryCollection(bytes);
      return query == null ? 'firestore_query' : 'firestore_query_$query';
    }
    final documentIndex = segments.indexOf('documents');
    if (documentIndex >= 0 && documentIndex + 1 < segments.length) {
      final documentPath = segments.skip(documentIndex + 1).toList();
      // Firestore document paths alternate collection/document segments. Use
      // the deepest collection so nested reads are not counted as materials.
      final collectionIndex = documentPath.length.isOdd
          ? documentPath.length - 1
          : documentPath.length - 2;
      if (collectionIndex >= 0) {
        final collection = _collectionLabels[documentPath[collectionIndex]];
        if (collection != null) return 'firestore_$collection';
        return 'firestore_other_document';
      }
    }
    if (uri.pathSegments.any(
      (part) => part.toLowerCase().contains('progress'),
    )) {
      return 'progress_function';
    }
    return 'firebase_api';
  }

  static String? _safeQueryCollection(List<int>? bytes) {
    if (bytes == null) return null;
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      final query = decoded is Map ? decoded['structuredQuery'] : null;
      final from = query is Map ? query['from'] : null;
      final first = from is List && from.isNotEmpty ? from.first : null;
      final id = first is Map ? first['collectionId'] : null;
      return _collectionLabels[id];
    } catch (_) {
      return null;
    }
  }
}

String? _safeDiagnosticToken(String value) =>
    RegExp(r'^[a-z0-9_]{1,48}$').hasMatch(value) ? value : 'other';

final class FirebaseHttpTrace {
  FirebaseHttpTrace({
    required this.requestId,
    required this.runId,
    required this.trigger,
    required this.method,
    required this.category,
    required this.requestBytes,
    required this.stats,
  });

  final String requestId;
  final String runId;
  final String trigger;
  final String method;
  final String category;
  final int? requestBytes;
  final FirebaseSyncRunStats? stats;
  final Stopwatch _watch = Stopwatch()..start();
  bool _headersLogged = false;
  bool _expectedNotFound = false;
  int _documents = 0;
  bool _documentCountRecorded = false;
  String? _serviceErrorCode;

  /// A missing optional Firestore document is a valid absence, not a failed
  /// synchronization request. Called by the document transport only for a
  /// 404 on a document read.
  void expectedDocumentNotFound() {
    if (_expectedNotFound) return;
    _expectedNotFound = true;
    stats?.expectedDocumentNotFound(category, requestId);
  }

  void failure() {
    if (!kDebugMode || _headersLogged) return;
    _headersLogged = true;
    stats?.headers(category, null, requestId);
    debugPrint(
      'ELP_SYNC_HTTP run=$runId request=$requestId trigger=$trigger method=$method '
      'category=$category direction=$_direction '
      'requestBytes=${requestBytes ?? "stream"} status=network_error '
      'headersMs=${_watch.elapsedMilliseconds}',
    );
  }

  void serviceErrorCode(String? code) {
    if (code == null || !RegExp(r'^[A-Z_]{2,40}$').hasMatch(code)) return;
    _serviceErrorCode = code;
  }

  void headers(int statusCode) {
    if (!kDebugMode || _headersLogged) return;
    _headersLogged = true;
    stats?.headers(category, statusCode, requestId);
    debugPrint(
      'ELP_SYNC_HTTP run=$runId request=$requestId trigger=$trigger method=$method '
      'category=$category direction=$_direction '
      'requestBytes=${requestBytes ?? "stream"} status=$statusCode '
      'headersMs=${_watch.elapsedMilliseconds}',
    );
  }

  String get _direction => switch (method) {
    'GET' => 'pull',
    'DELETE' => 'delete',
    _ when _isFirestoreReadCategory(category) => 'pull',
    _ => 'push',
  };

  Stream<List<int>> count(Stream<List<int>> source) async* {
    var responseBytes = 0;
    var complete = false;
    try {
      await for (final chunk in source) {
        responseBytes += chunk.length;
        yield chunk;
      }
      complete = true;
    } finally {
      if (kDebugMode) {
        stats?.responseBytes(category, responseBytes);
        if (!complete) stats?.bodyFailure(category);
        debugPrint(
          'ELP_SYNC_HTTP_BODY run=$runId request=$requestId category=$category '
          'responseBytes=$responseBytes durationMs=${_watch.elapsedMilliseconds} '
          'documents=${_documentCountRecorded ? _documents : "unknown"} '
          'serviceErrorCode=${_serviceErrorCode ?? "unknown"} '
          'complete=$complete',
        );
      }
    }
  }

  void documentCount(int count) {
    _documentCountRecorded = true;
    _documents += count;
    stats?.documents(category, count);
    if (!kDebugMode) return;
    debugPrint(
      'ELP_SYNC_HTTP_DOCS run=$runId request=$requestId '
      'category=$category documents=$_documents',
    );
  }
}

final class FirebaseSyncRunStats {
  final Map<String, _FirebaseSyncCategoryStats> _categories = {};
  final Map<String, String> _notFoundRequests = {};
  bool failed = false;

  bool get hasFailures => _categories.values.any((item) => item.failures > 0);

  void markFailure() => failed = true;

  void request(String category, String method, int? bytes) {
    final item = _categories.putIfAbsent(
      category,
      _FirebaseSyncCategoryStats.new,
    );
    item.requests++;
    if (method == 'GET' || _isFirestoreReadCategory(category)) {
      item.readRequests++;
    }
    if ((method == 'POST' && !_isFirestoreReadCategory(category)) ||
        method == 'PATCH' ||
        method == 'PUT') {
      item.writeRequests++;
    }
    if (method == 'DELETE') item.deleteRequests++;
    item.requestBytes += bytes ?? 0;
  }

  void headers(String category, int? statusCode, String requestId) {
    final item = _categories.putIfAbsent(
      category,
      _FirebaseSyncCategoryStats.new,
    );
    if (statusCode == null || statusCode >= 400) {
      item.failures++;
      if (statusCode == 404) _notFoundRequests[requestId] = category;
    }
  }

  void expectedDocumentNotFound(String category, String requestId) {
    final item = _categories.putIfAbsent(
      category,
      _FirebaseSyncCategoryStats.new,
    );
    item.missingDocuments++;
    // The status is provisionally counted when response headers arrive. The
    // document reader calls this only after confirming a 404 is an expected
    // optional-document lookup.
    if (_notFoundRequests.remove(requestId) == category && item.failures > 0) {
      item.failures--;
    }
  }

  void bodyFailure(String category) {
    final item = _categories.putIfAbsent(
      category,
      _FirebaseSyncCategoryStats.new,
    );
    item.failures++;
  }

  void responseBytes(String category, int bytes) {
    final item = _categories.putIfAbsent(
      category,
      _FirebaseSyncCategoryStats.new,
    );
    item.responseBytes += bytes;
  }

  void documents(String category, int count) {
    final item = _categories.putIfAbsent(
      category,
      _FirebaseSyncCategoryStats.new,
    );
    item.documents += count;
  }

  void log(String runId, String trigger) {
    for (final entry in _categories.entries) {
      final value = entry.value;
      debugPrint(
        'ELP_SYNC_TOTAL run=$runId trigger=$trigger category=${entry.key} '
        'requests=${value.requests} readRequests=${value.readRequests} '
        'writeRequests=${value.writeRequests} deletes=${value.deleteRequests} '
        'documents=${value.documents} requestBytes=${value.requestBytes} '
        'responseBytes=${value.responseBytes} '
        'missingDocuments=${value.missingDocuments} '
        'failures=${value.failures}',
      );
    }
  }
}

bool _isFirestoreReadCategory(String category) =>
    category.startsWith('firestore_query_') ||
    category.startsWith('firestore_journal_');

final class _FirebaseSyncCategoryStats {
  int requests = 0;
  int readRequests = 0;
  int writeRequests = 0;
  int deleteRequests = 0;
  int documents = 0;
  int missingDocuments = 0;
  int requestBytes = 0;
  int responseBytes = 0;
  int failures = 0;
}

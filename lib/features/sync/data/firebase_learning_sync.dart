import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../../core/sync/sync_contracts.dart';
import '../../learning_content/data/sqlite_learning_content_repository.dart';
import '../../learning_content/domain/learning_document.dart';
import '../../learning_content/domain/learning_document_codec.dart';
import '../../library/domain/reconciliation_sidecars.dart';
import 'firebase_documents.dart';
import 'firebase_storage_objects.dart';

/// Replicate a versioned selection of immutable blobs; retain validated history.
final class FirebaseLearningSync {
  FirebaseLearningSync({
    required this.uid,
    required this.documents,
    required this.objects,
    required this.repository,
    required this.consent,
    required this.readOnly,
  });

  final String uid;
  final FirebaseDocuments documents;
  final FirebaseStorageObjects objects;
  final SqliteLearningContentRepository repository;
  final SyncConsentProvider consent;
  final bool readOnly;

  // Serialize operations for the same material within this runtime.
  final _tails = <String, Future<void>>{};
  Future<T> _serial<T>(String materialId, Future<T> Function() action) async {
    final previous = _tails[materialId] ?? Future<void>.value();
    final work = previous.then((_) => action());
    final tail = work.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    _tails[materialId] = tail;
    try {
      return await work;
    } finally {
      if (identical(_tails[materialId], tail)) _tails.remove(materialId);
    }
  }

  static final _hash = RegExp(r'^[a-f0-9]{64}$');
  static final _segment = RegExp(r'^[A-Za-z0-9_-]{1,128}$');

  List<String> _collection(String materialId, {bool isPlatform = false}) =>
      isPlatform
      ? ['platformCatalog', 'v1', 'materials', materialId, 'learningDocuments']
      : ['users', uid, 'materials', materialId, 'learningDocuments'];
  String _path(String materialId, String objectId) =>
      'users/$uid/learning/$materialId/$objectId';
  bool _validPath(String materialId, String digest, Object? path) =>
      path == _path(materialId, digest) || path == _path(materialId, 'current');
  bool _validPlatformPath(String materialId, String digest, Object? path) {
    if (path is! String) return false;
    if (path == 'platform/learning/$materialId/$digest' ||
        path == 'platform/learning/$materialId/current') {
      return true;
    }
    final parts = path.split('/');
    return parts.length == 5 &&
        parts[0] == 'users' &&
        _segment.hasMatch(parts[1]) &&
        parts[2] == 'learning' &&
        parts[3] == materialId &&
        (parts[4] == digest || parts[4] == 'current');
  }

  List<String> _current(String materialId, {bool isPlatform = false}) => [
    ..._collection(materialId, isPlatform: isPlatform),
    'current',
  ];

  Future<bool> _authorized() => consent.isCloudSyncEnabled(uid);
  Future<void> _check() async {
    if (!await _authorized()) {
      throw const SyncFailure(
        SyncFailureKind.permissionDenied,
        'consent_required',
      );
    }
  }

  Never _invalid() => throw const SyncFailure(
    SyncFailureKind.invalidData,
    'invalid_learning_manifest',
  );

  /// Check the current manifest without overwriting a different revision.
  Future<bool> verifyIdenticalCurrent(
    String materialId,
    ReconciliationLearning source, {
    bool allowMissing = false,
  }) => _serial(materialId, () async {
    await _check();
    final manifest = await documents.readDocument(uid, _current(materialId));
    final digest = sha256.convert(source.bytes).toString();
    if (manifest == null) return allowMissing;
    if (!_validPath(materialId, digest, manifest['storagePath']) ||
        !_same(manifest, {
          'schemaVersion': 1,
          'ownerId': uid,
          'materialId': materialId,
          'documentId': source.documentId,
          'sha256': digest,
          'byteLength': source.bytes.length,
          'storagePath': manifest['storagePath']!,
        })) {
      return false;
    }
    await _verifiedRead(
      manifest['storagePath'] as String,
      digest,
      source.bytes.length,
    );
    await _check();
    final latest = await documents.readDocument(uid, _current(materialId));
    return latest != null && _same(latest, manifest);
  });

  /// Add a missing selection without changing any competing current manifest.
  /// The caller verifies the selected remote subtitle set first; local
  /// reconciliation validates the anchors again before retiring the alias.
  Future<bool> reconcileMissingCurrent(
    String materialId,
    ReconciliationLearning source,
  ) async {
    if (await verifyIdenticalCurrent(materialId, source)) return true;
    return _serial(materialId, () async {
      await _check();
      _requireWriter(materialId, source.documentId);
      if (source.bytes.isEmpty || source.bytes.length > maxLearningBytes) {
        _invalid();
      }
      final currentPath = _current(materialId);
      if (await documents.readDocument(uid, currentPath) != null) return false;
      final manifest = _manifest(materialId, source.documentId, source.bytes);
      await _storeBlob(manifest, source.bytes);
      await _check();
      await documents.createDocuments(uid, [
        (path: currentPath, record: manifest),
      ]);
      final after = await documents.readDocument(uid, currentPath);
      return after != null && _same(after, manifest);
    });
  }

  void _requireWriter(String materialId, String documentId) {
    if (readOnly || repository.ownerId != uid) {
      throw const SyncFailure(
        SyncFailureKind.permissionDenied,
        'learning_read_only',
      );
    }
    if (!_segment.hasMatch(materialId) || !_hash.hasMatch(documentId)) {
      _invalid();
    }
  }

  Map<String, Object> _manifest(
    String materialId,
    String documentId,
    List<int> bytes,
  ) {
    final digest = sha256.convert(bytes).toString();
    return {
      'schemaVersion': 1,
      'ownerId': uid,
      'materialId': materialId,
      'documentId': documentId,
      'sha256': digest,
      'byteLength': bytes.length,
      'storagePath': _path(materialId, digest),
    };
  }

  Future<void> _storeBlob(Map<String, Object> manifest, List<int> bytes) async {
    final path = manifest['storagePath'] as String;
    final digest = manifest['sha256'] as String;
    await _check();
    await objects.putLearningObject(
      uid: uid,
      path: path,
      bytes: bytes,
      digest: digest,
    );
    await _verifiedRead(path, digest, bytes.length);
  }

  Future<void> publish(String materialId, String documentId) =>
      _serial(materialId, () => _publish(materialId, documentId));

  Future<void> _publish(String materialId, String documentId) async {
    await _check();
    _requireWriter(materialId, documentId);
    final selected = await repository.current(materialId);
    // Superseded jobs must never overwrite a newer selected revision.
    if (selected == null || selected.revision.documentId != documentId) return;
    if (!selected.canLocate) _invalid();
    List<int>? bytes;
    try {
      bytes = await repository.exportRevision(materialId, documentId);
    } on LearningValidationException {
      _invalid();
    }
    if (bytes == null || bytes.isEmpty || bytes.length > maxLearningBytes) {
      _invalid();
    }
    final parent = await documents.readDocument(uid, [
      'users',
      uid,
      'materials',
      materialId,
    ]);
    if (parent == null) {
      throw const SyncFailure(
        SyncFailureKind.transient,
        'learning_material_not_published',
      );
    }
    if (parent['ownerId'] != uid ||
        parent['materialId'] != materialId ||
        parent['status'] != 'cloudReady') {
      _invalid();
    }
    final manifest = _manifest(materialId, documentId, bytes);
    final documentPath = _current(materialId);
    final existing = await documents.readVersionedDocument(uid, documentPath);
    await _storeBlob(manifest, bytes);
    await _check();
    if (existing == null || !_same(existing.fields, manifest)) {
      await documents.writeVersionedDocument(
        uid,
        documentPath,
        manifest,
        updateTime: existing?.updateTime,
      );
    }
    await _check();
    final after = await documents.readDocument(uid, documentPath);
    if (after == null || !_same(after, manifest)) _conflict();
    await repository.recordPublishedCurrent(
      materialId,
      documentId,
      authorized: _authorized,
    );
  }

  Never _conflict() => throw const SyncFailure(
    SyncFailureKind.transient,
    'learning_current_changed',
  );

  /// Explicit owner-only selection deletion. Retain immutable objects so a
  /// concurrent publication cannot lose its bytes. No historical fallback.
  Future<void> deleteCurrent(String materialId) =>
      _serial(materialId, () => _deleteCurrent(materialId));

  Future<void> _deleteCurrent(String materialId) async {
    await _check();
    if (readOnly || repository.ownerId != uid) {
      throw const SyncFailure(
        SyncFailureKind.permissionDenied,
        'learning_read_only',
      );
    }
    if (!_segment.hasMatch(materialId)) _invalid();
    final path = _current(materialId);
    final old = await documents.readVersionedDocument(uid, path);
    await _check();
    if (old != null) {
      if (old.updateTime == null) _invalid();
      await documents.deleteVersionedDocument(uid, path, old.updateTime!);
    }
    await _check();
    if (await documents.readDocument(uid, path) != null) _conflict();
    await repository.observeCloudCurrentMissing(
      materialId,
      authorized: _authorized,
      explicitDelete: true,
    );
  }

  /// Only current is authoritative; previously stored hash-path manifests are
  /// retained remotely but cannot resurrect deleted or superseded content.
  Future<({int cached, int pending, int invalid})> download(
    String materialId, {
    bool isPlatform = false,
  }) => _serial(materialId, () => _download(materialId, isPlatform: isPlatform));

  Future<({int cached, int pending, int invalid})> _download(
    String materialId, {
    bool isPlatform = false,
  }) async {
    await _check();
    if (!_segment.hasMatch(materialId)) _invalid();
    final currentPath = _current(materialId, isPlatform: isPlatform);
    final manifest = isPlatform
        ? await documents.readPlatformDocument(currentPath)
        : await documents.readDocument(uid, currentPath);
    if (manifest == null) {
      await repository.observeCloudCurrentMissing(
        materialId,
        authorized: _authorized,
      );
      return (cached: 0, pending: 0, invalid: 0);
    }
    final id = manifest['documentId'],
        digest = manifest['sha256'],
        size = manifest['byteLength'];
    final expectedOwner = isPlatform ? 'platform' : uid;
    final allowedKeys = const {
      'schemaVersion',
      'ownerId',
      'materialId',
      'documentId',
      'sha256',
      'byteLength',
      'storagePath',
      'scheduledDecisionId',
      'scheduledBinding',
    };
    if (manifest.keys.any((k) => !allowedKeys.contains(k)) ||
        manifest['schemaVersion'] != 1 ||
        manifest['ownerId'] != expectedOwner ||
        manifest['materialId'] != materialId ||
        id is! String ||
        !_hash.hasMatch(id) ||
        digest is! String ||
        !_hash.hasMatch(digest) ||
        size is! int ||
        size <= 0 ||
        size > maxLearningBytes ||
        !(isPlatform
            ? _validPlatformPath(materialId, digest, manifest['storagePath'])
            : _validPath(materialId, digest, manifest['storagePath']))) {
      return (cached: 0, pending: 0, invalid: 1);
    }
    List<int>? verified;
    List<int>? canonical;
    var cached = 0;
    try {
      final local = await repository.exportRevision(materialId, id);
      final saved = await repository.pendingRemoteBytes(materialId, id);
      bool matches(List<int>? data) =>
          data != null &&
          data.length == size &&
          sha256.convert(data).toString() == digest;
      verified = matches(local)
          ? local!
          : matches(saved)
          ? saved!
          : isPlatform
          ? await _verifiedPlatformRead(materialId, digest, size)
          : await _verifiedRead(
              manifest['storagePath'] as String,
              digest,
              size,
            );
      await _check();
      final latest = isPlatform
          ? await documents.readPlatformDocument(currentPath)
          : await documents.readDocument(uid, currentPath);
      if (latest == null || !_same(latest, manifest)) _conflict();
      // Verify raw Storage identity before converting legacy presentation bytes.
      // The repository still enforces canonical identity and subtitle anchors.
      canonical = normalizeVerifiedLearningBytes(
        verified,
        documentId: id,
        sha256Digest: digest,
        byteLength: size,
      );
      await repository.cacheRemote(
        materialId,
        canonical,
        expectedDocumentId: id,
        selectIfEmpty: false,
        authorized: _authorized,
      );
      cached =
          local != null && sha256.convert(local) == sha256.convert(canonical)
          ? 0
          : 1;
      await repository.selectCloudCurrent(
        materialId,
        id,
        authorized: _authorized,
      );
      return (cached: cached, pending: 0, invalid: 0);
    } on LearningValidationException catch (e) {
      if (canonical != null &&
          const [
            'missingSubtitle',
            'realign',
            'regenerate',
            'translationChanged',
          ].contains(e.code)) {
        try {
          await repository.rememberRemotePending(
            materialId,
            canonical,
            documentId: id,
            reason: e.code,
            authorized: _authorized,
          );
          return (cached: 0, pending: 1, invalid: 0);
        } on LearningValidationException {
          return (cached: 0, pending: 0, invalid: 1);
        }
      }
      return (cached: 0, pending: 0, invalid: 1);
    } on FormatException {
      return (cached: 0, pending: 0, invalid: 1);
    } on SyncFailure catch (e) {
      if (e.kind != SyncFailureKind.invalidData) rethrow;
      // Storage and Firestore are not a distributed transaction. Recheck the
      // manifest; a racing write must be retried rather than activated.
      final latest = isPlatform
          ? await documents.readPlatformDocument(currentPath)
          : await documents.readDocument(uid, currentPath);
      if (latest == null || !_same(latest, manifest)) _conflict();
      return (cached: 0, pending: 0, invalid: 1);
    }
  }

  Future<Uint8List> _verifiedPlatformRead(
    String materialId,
    String digest,
    int size,
  ) async {
    final bytes = await documents.readMaterialText(
      kind: 'learning',
      materialId: materialId,
      sha256: digest,
      scope: 'platform',
    );
    if (bytes.length != size || sha256.convert(bytes).toString() != digest) {
      _conflict();
    }
    return bytes;
  }

  Future<Uint8List> _verifiedRead(String path, String digest, int size) async {
    final buffer = BytesBuilder(copy: false);
    await for (final chunk in objects.readObject(uid, path)) {
      if (buffer.length + chunk.length > size) _conflict();
      buffer.add(chunk);
    }
    final bytes = buffer.takeBytes();
    if (bytes.length != size || sha256.convert(bytes).toString() != digest) {
      _conflict();
    }
    return bytes;
  }

  bool _same(Map<String, Object> a, Map<String, Object> b) =>
      a.length == b.length && a.entries.every((e) => b[e.key] == e.value);
}

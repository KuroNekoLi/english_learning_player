import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../../core/sync/sync_contracts.dart';
import '../../learning_content/data/sqlite_learning_content_repository.dart';
import '../../learning_content/domain/learning_document.dart';
import 'firebase_documents.dart';
import 'firebase_storage_objects.dart';

/// Replicate immutable revisions, not a mutable current pointer.
final class FirebaseLearningSync {
  const FirebaseLearningSync({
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

  static final _hash = RegExp(r'^[a-f0-9]{64}$');
  static final _segment = RegExp(r'^[A-Za-z0-9_-]{1,128}$');

  List<String> _collection(String materialId) => [
    'users',
    uid,
    'materials',
    materialId,
    'learningDocuments',
  ];
  String _path(String materialId, String digest) =>
      'users/$uid/learning/$materialId/$digest';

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

  Future<void> publish(String materialId, String documentId) async {
    await _check();
    if (readOnly || repository.ownerId != uid) {
      throw const SyncFailure(
        SyncFailureKind.permissionDenied,
        'learning_read_only',
      );
    }
    if (!_segment.hasMatch(materialId) || !_hash.hasMatch(documentId)) {
      _invalid();
    }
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
    final digest = sha256.convert(bytes).toString();
    final path = _path(materialId, digest);
    final manifest = <String, Object>{
      'schemaVersion': 1,
      'ownerId': uid,
      'materialId': materialId,
      'documentId': documentId,
      'sha256': digest,
      'byteLength': bytes.length,
      'storagePath': path,
    };
    final documentPath = [..._collection(materialId), documentId];
    final existing = await documents.readDocument(uid, documentPath);
    if (existing != null && !_same(existing, manifest)) _invalid();
    await _check();
    await objects.putLearningObject(
      uid: uid,
      path: path,
      bytes: bytes,
      digest: digest,
    );
    await _verifiedRead(path, digest, bytes.length);
    await _check();
    if (existing == null) {
      await documents.writeDocument(uid, documentPath, manifest);
    }
  }

  /// Missing/stale subtitles keep a verified local pending payload for retry. Invalid individual manifests do not hide other revisions.
  Future<({int cached, int pending, int invalid})> download(
    String materialId,
  ) async {
    await _check();
    if (!_segment.hasMatch(materialId)) _invalid();
    final manifests = await documents.listDocuments(
      uid,
      _collection(materialId),
    );
    var cached = 0, pending = 0, invalid = 0;
    final candidates = <String>[];
    for (final manifest in manifests) {
      final id = manifest['documentId'],
          digest = manifest['sha256'],
          size = manifest['byteLength'];
      if (manifest.length != 7 ||
          manifest['schemaVersion'] != 1 ||
          manifest['ownerId'] != uid ||
          manifest['materialId'] != materialId ||
          id is! String ||
          !_hash.hasMatch(id) ||
          digest is! String ||
          !_hash.hasMatch(digest) ||
          size is! int ||
          size <= 0 ||
          size > maxLearningBytes ||
          manifest['storagePath'] != _path(materialId, digest)) {
        invalid++;
        continue;
      }
      List<int>? verified;
      try {
        final local = await repository.exportRevision(materialId, id);
        if (local != null &&
            local.length == size &&
            sha256.convert(local).toString() == digest) {
          candidates.add(id);
          continue;
        }
        await _check();
        final saved = await repository.pendingRemoteBytes(materialId, id);
        final bytes =
            saved != null &&
                saved.length == size &&
                sha256.convert(saved).toString() == digest
            ? saved
            : await _verifiedRead(_path(materialId, digest), digest, size);
        verified = bytes;
        await _check();
        await repository.cacheRemote(
          materialId,
          bytes,
          expectedDocumentId: id,
          selectIfEmpty: false,
          authorized: _authorized,
        );
        candidates.add(id);
        cached++;
      } on LearningValidationException catch (e) {
        if (verified != null &&
            [
              'missingSubtitle',
              'realign',
              'regenerate',
              'translationChanged',
            ].contains(e.code)) {
          try {
            await repository.rememberRemotePending(
              materialId,
              verified,
              documentId: id,
              reason: e.code,
              authorized: _authorized,
            );
            pending++;
          } on LearningValidationException {
            invalid++;
          }
        } else {
          invalid++;
        }
      } on FormatException {
        invalid++;
      } on SyncFailure catch (e) {
        if (e.kind != SyncFailureKind.invalidData) rethrow;
        invalid++;
      }
    }
    if (candidates.isNotEmpty) {
      await repository.selectInitialRemoteRevision(
        materialId,
        candidates,
        authorized: _authorized,
      );
    }
    return (cached: cached, pending: pending, invalid: invalid);
  }

  Future<Uint8List> _verifiedRead(String path, String digest, int size) async {
    final buffer = BytesBuilder(copy: false);
    await for (final chunk in objects.readObject(uid, path)) {
      if (buffer.length + chunk.length > size) _invalid();
      buffer.add(chunk);
    }
    final bytes = buffer.takeBytes();
    if (bytes.length != size || sha256.convert(bytes).toString() != digest) {
      _invalid();
    }
    return bytes;
  }

  bool _same(Map<String, Object> a, Map<String, Object> b) =>
      a.length == b.length && a.entries.every((e) => b[e.key] == e.value);
}

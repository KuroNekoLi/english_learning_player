import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../../core/sync/sync_contracts.dart';
import '../../subtitles/domain/standalone_subtitle_file.dart';
import '../../subtitles/standalone_subtitle_file_repository.dart';
import 'firebase_documents.dart';
import 'firebase_storage_objects.dart';

/// Syncs original SRT files independently of subtitle tracks so unmatched
/// files and the complete imported folder hierarchy survive on every device.
final class FirebaseStandaloneSubtitleSync {
  const FirebaseStandaloneSubtitleSync({
    required this.uid,
    required this.localOwnerUid,
    required this.documents,
    required this.objects,
    required this.repository,
    required this.consent,
  });

  static const maxBytes = 2 * 1024 * 1024;
  final String uid;
  final String localOwnerUid;
  final FirebaseDocuments documents;
  final FirebaseStorageObjects objects;
  final StandaloneSubtitleFileRepository repository;
  final SyncConsentProvider consent;

  List<String> get _collection => ['users', uid, 'standaloneSubtitleFiles'];

  String _object(String fileId, String digest) =>
      'users/$uid/subtitles/standalone-$fileId/$digest';

  Future<void> publish({
    required String fileId,
    required String expectedSha256,
    required int expectedRevision,
    required String opId,
    required String payloadHash,
  }) async {
    await _checkConsent();
    final file = await repository.getStandaloneSubtitleFile(fileId);
    if (file == null) {
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'local_subtitle_file_missing',
      );
    }
    // A newer local edit has its own queued operation; retire this stale job.
    if (file.sha256 != expectedSha256 || file.revision != expectedRevision) {
      return;
    }
    _validateFile(file);
    final documentPath = [..._collection, file.id];
    final current = await documents.readVersionedDocument(uid, documentPath);
    if (current != null) {
      final remote = _decode(current.fields);
      if (_compare(remote, file) > 0) {
        final promoted = await repository.promoteLocalSourceVersion(
          file.id,
          minimumRevision: remote.revision + 1,
          updatedAtMs: DateTime.now().millisecondsSinceEpoch,
        );
        if (promoted != null) return;
        final bytes = await _verifiedRead(
          remote.storagePath,
          remote.sha256,
          remote.byteLength,
        );
        await repository.saveDownloadedStandaloneSubtitle(
          StandaloneSubtitleFile(
            ownerId: localOwnerUid,
            id: remote.id,
            bindingId: remote.bindingId,
            relativePath: remote.relativePath,
            sha256: remote.sha256,
            revision: remote.revision,
            createdAtMs: remote.createdAtMs,
            updatedAtMs: remote.updatedAtMs,
            originalBytes: bytes,
          ),
        );
        return;
      }
      if (_compare(remote, file) == 0) return;
    }

    final path = _object(file.id, file.sha256);
    await _checkConsent();
    await objects.putSubtitleObject(
      uid: uid,
      path: path,
      bytes: file.originalBytes,
      digest: file.sha256,
    );
    await _verifiedRead(path, file.sha256, file.byteLength);
    await _checkConsent();
    await documents.writeVersionedDocument(uid, documentPath, {
      'schemaVersion': 1,
      'ownerId': uid,
      'fileId': file.id,
      'bindingId': file.bindingId,
      'relativePath': file.relativePath,
      'sha256': file.sha256,
      'byteLength': file.byteLength,
      'revision': file.revision,
      'createdAtMs': file.createdAtMs,
      'updatedAtMs': file.updatedAtMs,
      'storagePath': path,
      'opId': opId,
      'payloadHash': payloadHash,
    }, updateTime: current?.updateTime);
  }

  Future<void> downloadAll() async {
    await _checkConsent();
    final manifests = await documents.listDocuments(uid, _collection);
    for (final fields in manifests) {
      final remote = _decode(fields);
      final local = await repository.getStandaloneSubtitleFile(remote.id);
      if (local?.isSource == true) continue;
      if (local != null && _compare(remote, local) <= 0) continue;
      final bytes = await _verifiedRead(
        remote.storagePath,
        remote.sha256,
        remote.byteLength,
      );
      await _checkConsent();
      await repository.saveDownloadedStandaloneSubtitle(
        StandaloneSubtitleFile(
          ownerId: localOwnerUid,
          id: remote.id,
          bindingId: remote.bindingId,
          relativePath: remote.relativePath,
          sha256: remote.sha256,
          revision: remote.revision,
          createdAtMs: remote.createdAtMs,
          updatedAtMs: remote.updatedAtMs,
          originalBytes: bytes,
        ),
      );
    }
  }

  Future<Uint8List> _verifiedRead(
    String path,
    String digest,
    int byteLength,
  ) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in objects.readObject(uid, path)) {
      if (builder.length + chunk.length > byteLength) _invalid();
      builder.add(chunk);
    }
    final bytes = builder.takeBytes();
    if (bytes.length != byteLength ||
        sha256.convert(bytes).toString() != digest) {
      _invalid();
    }
    return bytes;
  }

  _RemoteFile _decode(Map<String, Object> fields) {
    final id = fields['fileId'];
    final binding = fields['bindingId'];
    final path = fields['relativePath'];
    final digest = fields['sha256'];
    final length = fields['byteLength'];
    final revision = fields['revision'];
    final created = fields['createdAtMs'];
    final updated = fields['updatedAtMs'];
    final storagePath = fields['storagePath'];
    if (fields['schemaVersion'] != 1 ||
        fields['ownerId'] != uid ||
        id is! String ||
        id.isEmpty ||
        binding is! String ||
        binding.isEmpty ||
        path is! String ||
        !_validRelativePath(path) ||
        digest is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest) ||
        length is! int ||
        length <= 0 ||
        length > maxBytes ||
        revision is! int ||
        revision <= 0 ||
        created is! int ||
        created <= 0 ||
        updated is! int ||
        updated <= 0 ||
        storagePath != _object(id, digest)) {
      _invalid();
    }
    return _RemoteFile(
      id: id,
      bindingId: binding,
      relativePath: path,
      sha256: digest,
      byteLength: length,
      revision: revision,
      createdAtMs: created,
      updatedAtMs: updated,
      storagePath: storagePath as String,
    );
  }

  void _validateFile(StandaloneSubtitleFile file) {
    if (file.ownerId != localOwnerUid ||
        !_validRelativePath(file.relativePath) ||
        file.byteLength <= 0 ||
        file.byteLength > maxBytes ||
        file.revision <= 0 ||
        sha256.convert(file.originalBytes).toString() != file.sha256) {
      _invalid();
    }
  }

  bool _validRelativePath(String path) {
    final parts = path.split('/');
    return path.isNotEmpty &&
        !path.startsWith('/') &&
        path.toLowerCase().endsWith('.srt') &&
        !path.contains(r'\') &&
        parts.every((part) => part.isNotEmpty && part != '.' && part != '..');
  }

  int _compare(_RemoteFile remote, StandaloneSubtitleFile local) {
    final revision = remote.revision.compareTo(local.revision);
    if (revision != 0) return revision;
    final updated = remote.updatedAtMs.compareTo(local.updatedAtMs);
    return updated != 0 ? updated : remote.sha256.compareTo(local.sha256);
  }

  Future<void> _checkConsent() async {
    if (!await consent.isCloudSyncEnabled(uid)) {
      throw const SyncFailure(
        SyncFailureKind.permissionDenied,
        'consent_required',
      );
    }
  }

  static Never _invalid() => throw const SyncFailure(
    SyncFailureKind.invalidData,
    'invalid_cloud_subtitle_file',
  );
}

final class _RemoteFile {
  const _RemoteFile({
    required this.id,
    required this.bindingId,
    required this.relativePath,
    required this.sha256,
    required this.byteLength,
    required this.revision,
    required this.createdAtMs,
    required this.updatedAtMs,
    required this.storagePath,
  });

  final String id;
  final String bindingId;
  final String relativePath;
  final String sha256;
  final int byteLength;
  final int revision;
  final int createdAtMs;
  final int updatedAtMs;
  final String storagePath;
}

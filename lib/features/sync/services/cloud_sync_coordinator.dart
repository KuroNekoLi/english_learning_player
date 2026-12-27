import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../../library/domain/material_repository.dart';
import '../../../core/files/media_store.dart';
import '../../../core/account/account_scope.dart';
import '../../../core/sync/sqlite_sync_outbox.dart';
import '../../../core/sync/subtitle_outbox_entry.dart';
import '../../../core/sync/sync_contracts.dart';

enum SyncRunResult {
  idle,
  waitingForConsent,
  waitingForAuthentication,
  uploaded,
  retryScheduled,
  needsAttention,
}

typedef SyncClock = DateTime Function();
typedef SyncRandom = double Function();

final class CloudSyncCoordinator {
  CloudSyncCoordinator({
    required this._scope,
    required this._identityProvider,
    required this._consentProvider,
    required this._outbox,
    required this._materials,
    required this._mediaStore,
    required this._transport,
    this._publishSubtitles,
    this._publishStandaloneSubtitle,
    this._publishLearning,
    this._reconcileMaterial,
    SyncClock? clock,
    SyncRandom? random,
  }) : _clock = clock ?? DateTime.now,
       _random = random ?? Random().nextDouble;

  final AccountScope _scope;
  final SyncIdentityProvider _identityProvider;
  final SyncConsentProvider _consentProvider;
  final SyncOutbox _outbox;
  final MaterialRepository _materials;
  final MediaStore _mediaStore;
  final CloudSyncTransport _transport;
  final Future<void> Function(String materialId)? _publishSubtitles;
  final Future<void> Function({
    required String fileId,
    required String expectedSha256,
    required int expectedRevision,
    required String opId,
    required String payloadHash,
  })?
  _publishStandaloneSubtitle;
  final Future<void> Function(String materialId, String documentId)?
  _publishLearning;
  final Future<bool> Function(
    SyncOperation operation,
    CloudMaterialMetadata canonical,
  )?
  _reconcileMaterial;
  final SyncClock _clock;
  final SyncRandom _random;

  /// Requeues only standalone subtitle uploads rejected by the server.
  /// Call from an explicit user retry after confirming Firestore access.
  Future<int> retryPermissionDeniedStandaloneSubtitles() async {
    final identity = await _identityProvider.currentIdentity();
    if (identity == null || identity.uid != _scope.ownerId) return 0;
    if (!await _consentProvider.isCloudSyncEnabled(identity.uid)) return 0;
    final outbox = _outbox;
    final learning = outbox is SqliteSyncOutbox
        ? await outbox.retryLearningNeedsAttention(identity.uid, _clock()) +
              await outbox.retryMaterialIdentityConflicts(
                identity.uid,
                _clock(),
              )
        : 0;
    return learning +
        await _outbox.retryPermissionDeniedStandaloneSubtitles(
          identity.uid,
          _clock(),
        );
  }

  Future<SyncRunResult> runOne({
    void Function(SyncOperationKind)? onClaim,
  }) async {
    final identity = await _identityProvider.currentIdentity();
    if (identity == null) return SyncRunResult.waitingForAuthentication;
    if (identity.uid != _scope.ownerId) {
      throw StateError(
        'Authenticated UID does not match the local account scope.',
      );
    }
    if (!await _consentProvider.isCloudSyncEnabled(identity.uid)) {
      return SyncRunResult.waitingForConsent;
    }
    final now = _clock();
    await _outbox.resumeAuthenticated(identity.uid, now);
    final operation = await _outbox.claimNext(identity.uid, now);
    if (operation == null) return SyncRunResult.idle;

    // Observation must not change lease handling or delivery.
    try {
      onClaim?.call(operation.kind);
    } catch (_) {
      // Ignore UI observation failures.
    }
    try {
      if (operation.ownerId != identity.uid) {
        throw StateError(
          'Outbox operation owner does not match authenticated UID.',
        );
      }
      if (operation.kind == SyncOperationKind.subtitle) {
        return await _runSubtitleOperation(operation);
      }
      if (operation.kind == SyncOperationKind.standaloneSubtitle) {
        return await _runStandaloneSubtitleOperation(operation);
      }
      if (operation.kind == SyncOperationKind.learning) {
        final publish = _publishLearning;
        Object? decoded;
        try {
          decoded = jsonDecode(operation.payloadJson);
        } on FormatException {
          throw const SyncFailure(
            SyncFailureKind.invalidData,
            'invalid_learning_payload',
          );
        }
        if (publish == null ||
            decoded is! Map<String, dynamic> ||
            decoded.length != 3 ||
            decoded['schemaVersion'] != 1 ||
            decoded['materialId'] != operation.entityId ||
            decoded['documentId'] is! String ||
            !RegExp(r'^[a-f0-9]{64}$')
                .hasMatch(decoded['documentId'] as String) ||
            SqliteSyncOutbox.payloadHash(operation.payloadJson) !=
                operation.payloadHash) {
          throw const SyncFailure(
            SyncFailureKind.invalidData,
            'invalid_learning_payload',
          );
        }
        if (!await _stillSameIdentity(identity.uid)) {
          throw const SyncFailure(
            SyncFailureKind.unauthenticated,
            'account_changed',
          );
        }
        await _requireConsent(identity.uid);
        await publish(operation.entityId, decoded['documentId'] as String);
        if (!await _stillSameIdentity(identity.uid)) {
          throw const SyncFailure(
            SyncFailureKind.unauthenticated,
            'account_changed',
          );
        }
        await _requireConsent(identity.uid);
        await _outbox.complete(identity.uid, operation.opId, _clock());
        return SyncRunResult.uploaded;
      }
      final payload = _parsePayload(operation);
      final asset = await _materials.audioAssetForMaterial(operation.entityId);
      if (asset == null || asset.id != payload.assetId) {
        throw const SyncFailure(
          SyncFailureKind.invalidData,
          'local_asset_missing',
        );
      }
      if (asset.sha256 != payload.sha256 ||
          asset.byteLength != payload.byteLength ||
          asset.mediaType != payload.mediaType) {
        throw const SyncFailure(
          SyncFailureKind.invalidData,
          'local_metadata_mismatch',
        );
      }
      Stream<List<int>> openRead() => _mediaStore.read(asset.relativePath);
      await _verifyLocalFile(openRead(), asset);
      if (!await _stillSameIdentity(identity.uid)) {
        await _outbox.deferForAuthentication(
          identity.uid,
          operation.opId,
          _clock(),
        );
        return SyncRunResult.waitingForAuthentication;
      }

      await _requireConsent(identity.uid);
      final transport = _transport;
      if (transport is CloudMaterialIdentityReader) {
        final canonical = await (transport as CloudMaterialIdentityReader)
            .lookupMaterialIdentity(
              uid: identity.uid,
              sha256: asset.sha256,
              localMaterialId: operation.entityId,
            );
        if (canonical != null) {
          await _requireConsent(identity.uid);
          if (!await _stillSameIdentity(identity.uid)) {
            throw const SyncFailure(
              SyncFailureKind.unauthenticated,
              'account_changed',
            );
          }
          if (canonical.sha256 != asset.sha256 ||
              canonical.byteLength != asset.byteLength ||
              canonical.mediaType != asset.mediaType) {
            throw const SyncFailure(
              SyncFailureKind.invalidData,
              'material_identity_conflict',
            );
          }
          if (canonical.materialId == operation.entityId) {
            await _outbox.complete(identity.uid, operation.opId, _clock());
            return SyncRunResult.uploaded;
          }
          if (await _reconcileMaterial?.call(operation, canonical) ?? false) {
            // Reconciliation owns the same SQLite transaction as completion.
            return SyncRunResult.uploaded;
          }
          throw const SyncFailure(
            SyncFailureKind.invalidData,
            'material_identity_conflict',
          );
        }
      }
      final receipt = await _transport.uploadAsset(
        uid: identity.uid,
        asset: CloudMediaAsset(
          id: asset.id,
          sha256: asset.sha256,
          byteLength: asset.byteLength,
          mediaType: asset.mediaType,
        ),
        openRead: openRead,
        opId: operation.opId,
        payloadHash: operation.payloadHash,
      );
      _verifyReceipt(receipt, asset);
      if (!await _stillSameIdentity(identity.uid)) {
        await _outbox.deferForAuthentication(
          identity.uid,
          operation.opId,
          _clock(),
        );
        return SyncRunResult.waitingForAuthentication;
      }
      final metadata = CloudMaterialMetadata(
        materialId: payload.materialId,
        title: payload.title,
        sourceFileName: payload.sourceFileName,
        assetId: asset.id,
        sha256: asset.sha256,
        byteLength: asset.byteLength,
        mediaType: asset.mediaType,
        storagePath: receipt.storagePath,
        opId: operation.opId,
        payloadHash: operation.payloadHash,
      );
      await _requireConsent(identity.uid);
      await _transport.publishAsset(
        uid: identity.uid,
        metadata: CloudAssetMetadata(
          assetId: asset.id,
          sha256: asset.sha256,
          byteLength: asset.byteLength,
          mediaType: asset.mediaType,
          storagePath: receipt.storagePath,
          opId: operation.opId,
          payloadHash: operation.payloadHash,
        ),
      );
      if (!await _stillSameIdentity(identity.uid)) {
        await _outbox.deferForAuthentication(
          identity.uid,
          operation.opId,
          _clock(),
        );
        return SyncRunResult.waitingForAuthentication;
      }
      await _requireConsent(identity.uid);
      await _transport.publishMaterial(uid: identity.uid, metadata: metadata);
      if (!await _stillSameIdentity(identity.uid)) {
        await _outbox.deferForAuthentication(
          identity.uid,
          operation.opId,
          _clock(),
        );
        return SyncRunResult.waitingForAuthentication;
      }
      await _requireConsent(identity.uid);
      await _outbox.complete(identity.uid, operation.opId, _clock());
      return SyncRunResult.uploaded;
    } on SyncFailure catch (failure) {
      if (failure.code == 'consent_required') {
        await _outbox.release(identity.uid, operation.opId, _clock());
        return SyncRunResult.waitingForConsent;
      }
      if (failure.kind == SyncFailureKind.unauthenticated) {
        await _outbox.deferForAuthentication(
          identity.uid,
          operation.opId,
          _clock(),
        );
        return SyncRunResult.waitingForAuthentication;
      }
      if (failure.code == 'material_import_in_progress') {
        await _outbox.release(identity.uid, operation.opId, _clock());
        return SyncRunResult.retryScheduled;
      }
      final retryable = failure.kind == SyncFailureKind.transient;
      final retryAt = retryable
          ? nextRetryAt(_clock(), operation.attempts + 1, _random())
          : null;
      await _outbox.fail(
        ownerId: identity.uid,
        opId: operation.opId,
        code: failure.code,
        retryable: retryable,
        now: _clock(),
        retryAt: retryAt,
      );
      return retryable && operation.attempts + 1 < 8
          ? SyncRunResult.retryScheduled
          : SyncRunResult.needsAttention;
    } on AudioImportException catch (error) {
      final retryable = error.code != 'storedAssetMissing';
      await _outbox.fail(
        ownerId: identity.uid,
        opId: operation.opId,
        code: retryable
            ? 'local_file_unavailable'
            : 'local_asset_integrity_mismatch',
        retryable: retryable,
        now: _clock(),
        retryAt: retryable
            ? nextRetryAt(_clock(), operation.attempts + 1, _random())
            : null,
      );
      return !retryable || operation.attempts + 1 >= 8
          ? SyncRunResult.needsAttention
          : SyncRunResult.retryScheduled;
    }
  }

  Future<SyncRunResult> _runSubtitleOperation(SyncOperation operation) async {
    final uid = operation.ownerId;
    if (operation.payloadJson !=
            SubtitleOutboxEntry.payload(operation.entityId) ||
        SqliteSyncOutbox.payloadHash(operation.payloadJson) !=
            operation.payloadHash) {
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'invalid_outbox_payload',
      );
    }
    final publish = _publishSubtitles;
    if (publish == null) {
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'subtitle_publisher_missing',
      );
    }
    if (!await _stillSameIdentity(uid)) {
      throw const SyncFailure(
        SyncFailureKind.unauthenticated,
        'unauthenticated',
      );
    }
    if (!await _consentProvider.isCloudSyncEnabled(uid)) {
      throw const SyncFailure(
        SyncFailureKind.permissionDenied,
        'consent_required',
      );
    }
    await publish(operation.entityId);
    if (!await _stillSameIdentity(uid)) {
      throw const SyncFailure(
        SyncFailureKind.unauthenticated,
        'unauthenticated',
      );
    }
    if (!await _consentProvider.isCloudSyncEnabled(uid)) {
      throw const SyncFailure(
        SyncFailureKind.permissionDenied,
        'consent_required',
      );
    }
    await _outbox.complete(uid, operation.opId, _clock());
    return SyncRunResult.uploaded;
  }

  Future<SyncRunResult> _runStandaloneSubtitleOperation(
    SyncOperation operation,
  ) async {
    final uid = operation.ownerId;
    final publish = _publishStandaloneSubtitle;
    final decoded = jsonDecode(operation.payloadJson);
    if (publish == null ||
        decoded is! Map<String, dynamic> ||
        decoded.keys.toSet().difference({
          'schemaVersion',
          'fileId',
          'bindingId',
          'relativePath',
          'sha256',
          'byteLength',
          'revision',
          'updatedAtMs',
        }).isNotEmpty ||
        decoded['schemaVersion'] != 1 ||
        decoded['fileId'] != operation.entityId ||
        decoded['bindingId'] is! String ||
        decoded['relativePath'] is! String ||
        decoded['sha256'] is! String ||
        decoded['byteLength'] is! int ||
        decoded['revision'] is! int ||
        decoded['updatedAtMs'] is! int ||
        SqliteSyncOutbox.payloadHash(operation.payloadJson) !=
            operation.payloadHash) {
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'invalid_standalone_subtitle_payload',
      );
    }
    if (!await _stillSameIdentity(uid)) {
      await _outbox.deferForAuthentication(uid, operation.opId, _clock());
      return SyncRunResult.waitingForAuthentication;
    }
    await _requireConsent(uid);
    await publish(
      fileId: operation.entityId,
      expectedSha256: decoded['sha256'] as String,
      expectedRevision: decoded['revision'] as int,
      opId: operation.opId,
      payloadHash: operation.payloadHash,
    );
    if (!await _stillSameIdentity(uid)) {
      await _outbox.deferForAuthentication(uid, operation.opId, _clock());
      return SyncRunResult.waitingForAuthentication;
    }
    await _requireConsent(uid);
    await _outbox.complete(uid, operation.opId, _clock());
    return SyncRunResult.uploaded;
  }

  void _verifyReceipt(CloudAssetReceipt receipt, StoredAudioAsset asset) {
    final expectedPath =
        'users/${_scope.ownerId}/assets/${asset.id}/${asset.sha256}';
    if (receipt.storagePath != expectedPath ||
        receipt.sha256 != asset.sha256 ||
        receipt.byteLength != asset.byteLength ||
        receipt.mediaType != asset.mediaType) {
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'cloud_asset_integrity_mismatch',
      );
    }
  }

  Future<void> _verifyLocalFile(
    Stream<List<int>> stream,
    StoredAudioAsset asset,
  ) async {
    if (asset.byteLength <= 0 || asset.byteLength > maxMediaAssetBytes) {
      _invalidLocalAsset();
    }
    var length = 0;
    final digest = await sha256
        .bind(
          stream.map((chunk) {
            length += chunk.length;
            if (length > asset.byteLength) _invalidLocalAsset();
            return chunk;
          }),
        )
        .first;
    if (length != asset.byteLength || digest.toString() != asset.sha256) {
      _invalidLocalAsset();
    }
  }

  Never _invalidLocalAsset() => throw const SyncFailure(
    SyncFailureKind.invalidData,
    'local_asset_integrity_mismatch',
  );

  Future<void> _requireConsent(String uid) async {
    if (!await _consentProvider.isCloudSyncEnabled(uid)) {
      throw const SyncFailure(
        SyncFailureKind.permissionDenied,
        'consent_required',
      );
    }
  }

  Future<bool> _stillSameIdentity(String uid) async =>
      (await _identityProvider.currentIdentity())?.uid == uid;

  _MaterialPayload _parsePayload(SyncOperation operation) {
    if (SqliteSyncOutbox.payloadHash(operation.payloadJson) !=
        operation.payloadHash) {
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'outbox_payload_hash_mismatch',
      );
    }
    try {
      final json = jsonDecode(operation.payloadJson) as Map<String, dynamic>;
      if (json['schemaVersion'] != 1 ||
          json['materialId'] != operation.entityId) {
        throw const FormatException();
      }
      return _MaterialPayload(
        materialId: json['materialId'] as String,
        title: json['title'] as String,
        sourceFileName: json['sourceFileName'] as String?,
        assetId: json['assetId'] as String,
        sha256: json['sha256'] as String,
        byteLength: json['byteLength'] as int,
        mediaType: json['mediaType'] as String,
      );
    } on Object {
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'invalid_outbox_payload',
      );
    }
  }
}

DateTime nextRetryAt(DateTime now, int attempt, double randomValue) {
  if (attempt < 1 || randomValue < 0 || randomValue > 1) {
    throw ArgumentError('Retry attempt and random value are out of range.');
  }
  final seconds = min(60, 1 << min(attempt - 1, 6));
  final delayMs = (seconds * 500 + seconds * 500 * randomValue).round();
  return now.add(Duration(milliseconds: delayMs));
}

final class _MaterialPayload {
  const _MaterialPayload({
    required this.materialId,
    required this.title,
    required this.sourceFileName,
    required this.assetId,
    required this.sha256,
    required this.byteLength,
    required this.mediaType,
  });

  final String materialId;
  final String title;
  final String? sourceFileName;
  final String assetId;
  final String sha256;
  final int byteLength;
  final String mediaType;
}

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show QueryRow, driftRuntimeOptions;
import 'package:english_learning_player/core/db/account_database_service.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/core/db/account_scope.dart';
import 'package:english_learning_player/core/sync/sqlite_sync_outbox.dart';
import 'package:english_learning_player/core/sync/sync_contracts.dart';
import 'package:english_learning_player/core/files/app_media_store.dart';
import 'package:english_learning_player/features/library/data/sqlite_material_repository.dart';
import 'package:english_learning_player/features/library/data/sqlite_audio_identity_reconciler.dart';
import 'package:english_learning_player/features/library/domain/reconciliation_sidecars.dart';
import 'package:english_learning_player/features/learning_content/data/sqlite_learning_content_repository.dart';
import 'package:english_learning_player/features/library/domain/audio_import_source.dart';
import 'package:english_learning_player/features/library/material_repository.dart';
import 'package:english_learning_player/features/library/services/audio_import_service.dart';
import 'package:english_learning_player/features/subtitles/services/subtitle_import_service.dart';
import 'package:english_learning_player/features/sync/services/cloud_sync_coordinator.dart';

import '../../fakes/fake_cloud_sync.dart';

import 'package:flutter_test/flutter_test.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory root;
  late AccountDatabaseService files;
  late AccountScope scope;
  late SqliteMaterialRepository materials;
  late LocalDatabase database;
  late SqliteSyncOutbox outbox;
  late FakeSyncIdentityProvider identity;
  late FakeSyncConsentProvider consent;
  late FakeCloudSyncTransport transport;
  late DateTime now;
  late CloudSyncCoordinator coordinator;

  CloudSyncCoordinator makeCoordinator({
    Future<void> Function(String)? publishSubtitles,
    Future<bool> Function(String, ReconciliationSidecars)? verifySidecars,
  }) => CloudSyncCoordinator(
    scope: scope,
    identityProvider: identity,
    consentProvider: consent,
    outbox: outbox,
    materials: materials,
    mediaStore: AppMediaStore(storage: files, scope: scope),
    transport: transport,
    publishSubtitles: publishSubtitles,
    reconcileMaterial: SqliteAudioIdentityReconciler(
      scope,
      database,
      verifySidecars: verifySidecars,
      authorized: () async => consent.enabled,
    ).reconcile,
    clock: () => now,
    random: () => 0.5,
  );

  setUp(() async {
    root = await Directory.systemTemp.createTemp('elp-wp08-');
    files = AccountDatabaseService(supportDirectory: root);
    scope = AccountScope('alice');
    database = await files.open(scope);
    materials = SqliteMaterialRepository(scope: scope, database: database);
    outbox = SqliteSyncOutbox(scope: scope, db: database);
    identity = FakeSyncIdentityProvider(const SyncIdentity('alice'));
    consent = FakeSyncConsentProvider();
    transport = FakeCloudSyncTransport();
    now = DateTime.now().toUtc();
    coordinator = makeCoordinator();
    await _importOne(materials, files, scope);
    now = DateTime.now().toUtc().add(const Duration(seconds: 1));
  });

  tearDown(() async {
    await materials.close();
    await root.delete(recursive: true);
  });

  Future<CloudMaterialMetadata> canonical(String id) async {
    final local = (await materials.listMaterials()).single;
    final asset = (await materials.audioAssetForMaterial(local.id))!;
    return CloudMaterialMetadata(
      materialId: id,
      title: 'Canonical',
      assetId: 'remote-asset',
      sha256: asset.sha256,
      byteLength: asset.byteLength,
      mediaType: asset.mediaType,
      storagePath: 'users/alice/assets/remote-asset/${asset.sha256}',
      opId: 'remote-op',
      payloadHash: 'a' * 64,
    );
  }

  test(
    'existing same canonical ID completes without uploading again',
    () async {
      final local = (await materials.listMaterials()).single;
      transport.canonicalMaterial = await canonical(local.id);
      expect(await coordinator.runOne(), SyncRunResult.uploaded);
      expect(transport.uploadCount, 0);
      expect(transport.assetMetadataCount, 0);
      expect(transport.materialMetadataCount, 0);
      expect(
        (await _onlyOutboxRow(database)).read<String>('state'),
        'completed',
      );
    },
  );

  test('identity failure is blocked before any upload', () async {
    transport.identityFailure = const SyncFailure(
      SyncFailureKind.invalidData,
      'material_identity_dangling',
    );
    expect(await coordinator.runOne(), SyncRunResult.needsAttention);
    expect(transport.uploadCount, 0);
    expect(
      (await _onlyOutboxRow(database)).read<String>('last_error'),
      'material_identity_dangling',
    );
  });

  test('audio-only alias adopts projected canonical and preserves source and bytes', () async {
    final remote = await canonical('canonical-id');
    transport.canonicalMaterial = remote;
    await materials.upsertCloudMaterialDelta(remote);
    expect((await materials.listMaterials()), hasLength(2));
    expect(await coordinator.runOne(), SyncRunResult.uploaded);
    expect(transport.uploadCount, 0);
    final list = await materials.listMaterials();
    expect(list.single.id, remote.materialId);
    expect(list.single.hasOfflineAudio, isTrue);
    final sources = await database
        .customSelect('SELECT material_id FROM material_sources')
        .get();
    expect(sources.single.read<String>('material_id'), remote.materialId);
    expect((await _onlyOutboxRow(database)).read<String>('state'), 'completed');
  });

  test(
    'authored subtitle blocks alias adoption without losing original',
    () async {
      final local = (await materials.listMaterials()).single;
      await _importSubtitle(local, materials, 'Keep this');
      final remote = await canonical('canonical-id');
      transport.canonicalMaterial = remote;
      await materials.upsertCloudMaterialDelta(remote);
      expect(await coordinator.runOne(), SyncRunResult.needsAttention);
      expect(transport.uploadCount, 0);
      expect((await materials.listMaterials()), hasLength(2));
      expect(await materials.listSubtitleTracks(local.id), hasLength(1));
      final jobs = await database
          .customSelect(
            "SELECT state,last_error FROM sync_outbox WHERE entity_type='material'",
          )
          .get();
      expect(
        jobs.single.read<String>('last_error'),
        'material_identity_conflict',
      );
      expect(await coordinator.retryPermissionDeniedStandaloneSubtitles(), 1);
      expect(await coordinator.runOne(), SyncRunResult.needsAttention);
      expect(transport.uploadCount, 0);
    },
  );

  test(
    'verified sidecar adoption preserves track and completes dependent job',
    () async {
      final local = (await materials.listMaterials()).single;
      await _importSubtitle(local, materials, 'Keep this');
      final original = (await materials.listSubtitleTracks(local.id)).single;
      final remote = await canonical('canonical-id');
      transport.canonicalMaterial = remote;
      await materials.upsertCloudMaterialDelta(remote);
      coordinator = makeCoordinator(
        verifySidecars: (target, evidence) async {
          expect(target, remote.materialId);
          expect(evidence.tracks.single.id, original.id);
          return true;
        },
      );
      expect(await coordinator.runOne(), SyncRunResult.uploaded);
      expect(transport.uploadCount, 0);
      expect((await materials.listMaterials()).single.id, remote.materialId);
      final tracks = await materials.listSubtitleTracks(remote.materialId);
      expect(tracks.single.id, original.id);
      expect(tracks.single.originalBytes, original.originalBytes);
      expect(tracks.single.isSelected, true);
      expect(await coordinator.runOne(), SyncRunResult.idle);
      expect(
        (await _subtitleOperations(database)).single.read<String>('state'),
        'completed',
      );
    },
  );

  test(
    'remote sidecar conflict preserves alias and queued publication',
    () async {
      final local = (await materials.listMaterials()).single;
      await _importSubtitle(local, materials, 'Keep this');
      final remote = await canonical('canonical-id');
      transport.canonicalMaterial = remote;
      await materials.upsertCloudMaterialDelta(remote);
      coordinator = makeCoordinator(verifySidecars: (_, _) async => false);
      expect(await coordinator.runOne(), SyncRunResult.needsAttention);
      expect((await materials.listMaterials()), hasLength(2));
      expect(await materials.listSubtitleTracks(local.id), hasLength(1));
      expect(
        (await _subtitleOperations(database)).single.read<String>('state'),
        'queued',
      );
      expect(transport.uploadCount, 0);
    },
  );

  test(
    'different selected local target subtitle blocks before remote write',
    () async {
      final local = (await materials.listMaterials()).single;
      await _importSubtitle(local, materials, 'Keep this');
      final remote = await canonical('canonical-id');
      transport.canonicalMaterial = remote;
      await materials.upsertCloudMaterialDelta(remote);
      final target = (await materials.listMaterials()).singleWhere(
        (m) => m.id == remote.materialId,
      );
      await _importSubtitle(target, materials, 'Other version');
      coordinator = makeCoordinator(
        verifySidecars: (_, _) async => throw StateError('must not publish'),
      );
      expect(await coordinator.runOne(), SyncRunResult.needsAttention);
      expect((await materials.listMaterials()), hasLength(2));
      expect(
        (await materials.listSubtitleTracks(target.id)).single.cues.single.text,
        'Other version',
      );
    },
  );

  test('sidecar changed during verification prevents retirement', () async {
    final local = (await materials.listMaterials()).single;
    await _importSubtitle(local, materials, 'Keep this');
    final remote = await canonical('canonical-id');
    transport.canonicalMaterial = remote;
    await materials.upsertCloudMaterialDelta(remote);
    coordinator = makeCoordinator(
      verifySidecars: (_, _) async {
        await _importSubtitle(local, materials, 'Changed');
        return true;
      },
    );
    expect(await coordinator.runOne(), SyncRunResult.needsAttention);
    expect((await materials.listMaterials()), hasLength(2));
    expect(
      (await materials.listSubtitleTracks(local.id))
          .any((t) => t.isSelected && t.cues.single.text == 'Changed'),
      true,
    );
  });

  test(
    'verified identical learning revision migrates and validates anchors',
    () async {
      final local = (await materials.listMaterials()).single;
      const fixture = 'test/fixtures/learning_content/synthetic';
      await SubtitleImportService(repository: materials)
          .importAutoDetectedBytes(
            ownerId: scope.ownerId,
            materialId: local.id,
            sourceName: 'synthetic.srt',
            bytes: File('$fixture.srt').readAsBytesSync(),
            manual: true,
          );
      final learning = SqliteLearningContentRepository(
        scope: scope,
        database: database,
      );
      final original = await learning.publish(
        local.id,
        File('$fixture.learning.json').readAsBytesSync(),
      );
      final bytes = (await learning.exportRevision(
        local.id,
        original.documentId,
      ))!;
      final remote = await canonical('canonical-id');
      transport.canonicalMaterial = remote;
      await materials.upsertCloudMaterialDelta(remote);
      coordinator = makeCoordinator(
        verifySidecars: (target, evidence) async {
          expect(evidence.learning!.documentId, original.documentId);
          expect(evidence.learning!.bytes, bytes);
          expect(evidence.tracks, hasLength(2));
          return true;
        },
      );
      expect(await coordinator.runOne(), SyncRunResult.uploaded);
      final current = (await learning.current(remote.materialId))!;
      expect(current.canLocate, true);
      expect(current.revision.documentId, original.documentId);
      expect(
        await learning.exportRevision(remote.materialId, original.documentId),
        bytes,
      );
      expect(await learning.history(local.id), isEmpty);
      expect((await materials.listMaterials()).single.id, remote.materialId);
      expect(await coordinator.runOne(), SyncRunResult.idle);
    },
  );

  test(
    'uploads verified local bytes then publishes metadata and CloudReady',
    () async {
      final rows = await database
          .customSelect('SELECT * FROM sync_outbox')
          .get();
      expect(rows, hasLength(1));
      expect(rows.single.read<String>('state'), 'queued');
      expect(
        rows.single.read<int>('next_retry_at_ms'),
        lessThanOrEqualTo(now.millisecondsSinceEpoch),
      );
      expect(await coordinator.runOne(), SyncRunResult.uploaded);
      expect(transport.uploadCount, 1);
      expect(transport.assetMetadataCount, 1);
      expect(transport.materialMetadataCount, 1);
      final materialData = transport.lastMaterialMetadata!.toFirestoreDocument(
        'alice',
      );
      expect(materialData['ownerId'], 'alice');
      expect(materialData['status'], 'cloudReady');
      expect(materialData.containsKey('localPath'), isFalse);
      expect(transport.lastAssetMetadata!.toStorageCustomMetadata('alice'), {
        'ownerId': 'alice',
        'assetId': transport.lastAssetMetadata!.assetId,
        'sha256': transport.lastAssetMetadata!.sha256,
        'opId': transport.lastAssetMetadata!.opId,
        'payloadHash': transport.lastAssetMetadata!.payloadHash,
      });
      expect(
        (await materials.listMaterials()).single.status,
        MaterialStatus.cloudReady,
      );
      expect(await coordinator.runOne(), SyncRunResult.idle);
      expect(transport.uploadCount, 1);
    },
  );

  test(
    'metadata failure retries with same opId without claiming CloudReady early',
    () async {
      transport.materialMetadataFailure = const SyncFailure(
        SyncFailureKind.transient,
        'emulator_unavailable',
      );
      expect(await coordinator.runOne(), SyncRunResult.retryScheduled);
      final firstOp = transport.lastOpId;
      expect(
        (await materials.listMaterials()).single.status,
        MaterialStatus.localReady,
      );
      var operation = await _onlyOutboxRow(database);
      expect(operation.read<String>('state'), 'queued');
      expect(operation.read<int>('attempts'), 1);
      expect(operation.read<String>('last_error'), 'emulator_unavailable');

      transport.materialMetadataFailure = null;
      now = now.add(const Duration(minutes: 1));
      expect(await coordinator.runOne(), SyncRunResult.uploaded);
      expect(transport.lastOpId, firstOp);
      expect(transport.uploadCount, 2);
      expect(
        (await materials.listMaterials()).single.status,
        MaterialStatus.cloudReady,
      );
      operation = await _onlyOutboxRow(database);
      expect(operation.read<String>('state'), 'completed');
    },
  );

  test('pauses without auth and resumes the same durable operation for the same UID', () async {
    identity.identity = null;
    expect(await coordinator.runOne(), SyncRunResult.waitingForAuthentication);
    expect(
      (await materials.listMaterials()).single.status,
      MaterialStatus.localReady,
    );
    expect((await _onlyOutboxRow(database)).read<String>('state'), 'queued');

    identity.identity = const SyncIdentity('alice');
    expect(await coordinator.runOne(), SyncRunResult.uploaded);
    expect(transport.uploadCount, 1);
  });

  test(
    'requires explicit cloud-sync consent before dispatching imported media',
    () async {
      consent.enabled = false;
      expect(await coordinator.runOne(), SyncRunResult.waitingForConsent);
      expect(transport.uploadCount, 0);
      expect(
        (await materials.listMaterials()).single.status,
        MaterialStatus.localReady,
      );
      consent.enabled = true;
      expect(await coordinator.runOne(), SyncRunResult.uploaded);
    },
  );

  test('releasing consent after upload keeps the operation queued', () async {
    transport.afterUpload = () async => consent.enabled = false;
    expect(await coordinator.runOne(), SyncRunResult.waitingForConsent);
    expect(transport.assetMetadataCount, 0);
    expect(transport.materialMetadataCount, 0);
    expect((await _onlyOutboxRow(database)).read<String>('state'), 'queued');

    consent.enabled = true;
    transport.afterUpload = null;
    expect(await coordinator.runOne(), SyncRunResult.uploaded);
  });

  test(
    'account change during blob transfer pauses before publishing metadata',
    () async {
      transport.afterUpload = () async {
        identity.identity = const SyncIdentity('bob');
      };
      expect(
        await coordinator.runOne(),
        SyncRunResult.waitingForAuthentication,
      );
      expect(transport.materialMetadataCount, 0);
      expect(
        (await _onlyOutboxRow(database)).read<String>('state'),
        'waitingForAuth',
      );

      identity.identity = const SyncIdentity('alice');
      transport.afterUpload = null;
      expect(await coordinator.runOne(), SyncRunResult.uploaded);
    },
  );

  test(
    'permanent permission failure becomes visible error and does not retry',
    () async {
      transport.uploadFailure = const SyncFailure(
        SyncFailureKind.permissionDenied,
        'permission_denied',
      );
      expect(await coordinator.runOne(), SyncRunResult.needsAttention);
      expect(
        (await materials.listMaterials()).single.status,
        MaterialStatus.error,
      );
      final row = await _onlyOutboxRow(database);
      expect(row.read<String>('state'), 'needsAttention');
      expect(row.read<int>('attempts'), 0);
      expect(transport.materialMetadataCount, 0);
    },
  );

  test('invalid local media integrity stops before network writes', () async {
    final material = (await materials.listMaterials()).single;
    final asset = (await materials.audioAssetForMaterial(material.id))!;
    await files.resolveMediaFile(scope, asset.relativePath).writeAsBytes([
      9,
      9,
      9,
    ]);
    expect(await coordinator.runOne(), SyncRunResult.needsAttention);
    expect(transport.uploadCount, 0);
    expect(
      (await materials.listMaterials()).single.status,
      MaterialStatus.error,
    );
  });

  test('limits transient retry count and applies capped jitter', () async {
    transport.uploadFailure = const SyncFailure(
      SyncFailureKind.transient,
      'offline',
    );
    for (var attempt = 1; attempt <= 8; attempt++) {
      final result = await coordinator.runOne();
      final retryRow = await _onlyOutboxRow(database);
      expect(
        result,
        attempt == 8
            ? SyncRunResult.needsAttention
            : SyncRunResult.retryScheduled,
        reason:
            'retry attempt $attempt, persisted=${retryRow.read<int>('attempts')} state=${retryRow.read<String>('state')}',
      );
      expect(retryRow.read<int>('attempts'), attempt);
      now = now.add(const Duration(minutes: 2));
    }
    final row = await _onlyOutboxRow(database);
    expect(row.read<int>('attempts'), 8);
    expect(row.read<String>('state'), 'needsAttention');
    final opId = row.read<String>('op_id');
    expect(
      nextRetryAt(DateTime.utc(2026), 10, 0.5),
      DateTime.utc(2026).add(const Duration(seconds: 45)),
    );
    transport.uploadFailure = null;
    await outbox.retryNeedsAttention('alice', opId, now);
    expect(
      (await materials.listMaterials()).single.status,
      MaterialStatus.localReady,
    );
    expect(await coordinator.runOne(), SyncRunResult.uploaded);
    expect(transport.lastOpId, opId);
  });

  test(
    'manual retry requeues only standalone subtitle 403 operations',
    () async {
      final materialOpId = (await _onlyOutboxRow(database))
          .read<String>('op_id');
      await database.customStatement(
        "UPDATE sync_outbox SET state = 'needsAttention', last_error = 'firebase_http_403' WHERE op_id = ?",
        [materialOpId],
      );
      final subtitleOpId = await database.transaction(
        () => SqliteSyncOutbox.enqueueStandaloneSubtitleInTransaction(
          db: database,
          ownerId: 'alice',
          fileId: 'lesson-file',
          bindingId: 'folder-binding',
          relativePath: 'lesson/lesson.en.srt',
          sha256: 'a' * 64,
          byteLength: 20,
          revision: 1,
          updatedAtMs: now.millisecondsSinceEpoch,
          nowMs: now.millisecondsSinceEpoch,
        ),
      );
      await database.customStatement(
        "UPDATE sync_outbox SET state = 'needsAttention', last_error = 'firebase_http_403' WHERE op_id = ?",
        [subtitleOpId],
      );

      expect(await coordinator.retryPermissionDeniedStandaloneSubtitles(), 1);
      final rows = await database
          .customSelect(
            'SELECT entity_type, state, last_error FROM sync_outbox ORDER BY entity_type',
          )
          .get();
      final subtitle = rows.singleWhere(
        (row) => row.read<String>('entity_type') == 'standaloneSubtitle',
      );
      final material = rows.singleWhere(
        (row) => row.read<String>('entity_type') == 'material',
      );
      expect(subtitle.read<String>('state'), 'queued');
      expect(subtitle.readNullable<String>('last_error'), isNull);
      expect(material.read<String>('state'), 'needsAttention');
      expect(material.readNullable<String>('last_error'), 'firebase_http_403');
      expect(await coordinator.retryPermissionDeniedStandaloneSubtitles(), 0);
    },
  );

  test(
    'duplicate local import does not create another cloud operation',
    () async {
      final importer = AudioImportService(
        repository: materials,
        mediaStore: AppMediaStore(storage: files, scope: scope),
      );
      final duplicate = await importer.importAudio(
        AudioImportSource(
          sourceKey: 'source-key',
          name: 'lesson.mp3',
          openRead: () async* {
            yield [1, 2, 3, 4];
          },
        ),
      );
      expect(duplicate.wasDuplicate, isTrue);
      expect(
        await database.customSelect('SELECT op_id FROM sync_outbox').get(),
        hasLength(1),
      );
    },
  );

  test('outbox cannot be queried through a different owner scope', () async {
    await expectLater(outbox.claimNext('bob', now), throwsArgumentError);
  });

  test('material insert and outbox enqueue roll back together', () async {
    await database.customStatement('''
      CREATE TRIGGER reject_test_outbox BEFORE INSERT ON sync_outbox
      BEGIN SELECT RAISE(ABORT, 'injected outbox failure'); END
    ''');
    final importer = AudioImportService(
      repository: materials,
      mediaStore: AppMediaStore(storage: files, scope: scope),
    );
    await expectLater(
      importer.importAudio(
        AudioImportSource(
          sourceKey: 'source-that-fails',
          name: 'different.mp3',
          openRead: () async* {
            yield [5, 6, 7, 8];
          },
        ),
      ),
      throwsA(isA<Exception>()),
    );
    final library = await materials.listMaterials();
    expect(library, hasLength(1));
    expect(library.single.title, 'lesson');
    expect(
      await database.customSelect('SELECT op_id FROM sync_outbox').get(),
      hasLength(1),
    );
  });

  test('queued cloud operation survives database reopen', () async {
    await materials.close();
    database = await files.open(scope);
    materials = SqliteMaterialRepository(scope: scope, database: database);
    outbox = SqliteSyncOutbox(scope: scope, db: database);
    coordinator = CloudSyncCoordinator(
      scope: scope,
      identityProvider: identity,
      consentProvider: consent,
      outbox: outbox,
      materials: materials,
      mediaStore: AppMediaStore(storage: files, scope: scope),
      transport: transport,
      clock: () => now,
      random: () => 0.5,
    );

    expect(await coordinator.runOne(), SyncRunResult.uploaded);
    expect(
      (await materials.listMaterials()).single.status,
      MaterialStatus.cloudReady,
    );
  });

  test('rejects a UID that differs from its local account scope', () async {
    identity.identity = const SyncIdentity('bob');
    await expectLater(coordinator.runOne(), throwsStateError);
    expect(transport.uploadCount, 0);
  });

  test('subtitle release waits for audio, retries after restart and keeps CloudReady', () async {
    final material = (await materials.listMaterials()).single;
    await _importSubtitle(material, materials, 'First');
    await _importSubtitle(material, materials, 'Latest');
    now = DateTime.now().toUtc().add(const Duration(seconds: 1));
    var publications = 0;
    coordinator = makeCoordinator(
      publishSubtitles: (id) async {
        publications++;
        throw const SyncFailure(
          SyncFailureKind.transient,
          'network_unavailable',
        );
      },
    );
    final before = await _subtitleOperations(database);
    expect(before, hasLength(1));
    final opId = before.single.read<String>('op_id');
    expect(await coordinator.runOne(), SyncRunResult.uploaded);
    expect(publications, 0);
    expect(await coordinator.runOne(), SyncRunResult.retryScheduled);
    expect(await coordinator.runOne(), SyncRunResult.idle);
    expect(
      (await materials.listMaterials()).single.status,
      MaterialStatus.cloudReady,
    );

    await materials.close();
    database = await files.open(scope);
    materials = SqliteMaterialRepository(scope: scope, database: database);
    outbox = SqliteSyncOutbox(scope: scope, db: database);
    coordinator = makeCoordinator(
      publishSubtitles: (id) async {
        publications++;
        expect(id, material.id);
        final tracks = await materials.listSubtitleTracks(id);
        expect(
          tracks.singleWhere((track) => track.isSelected).cues.single.text,
          'Latest',
        );
      },
    );
    now = now.add(const Duration(seconds: 2));
    expect(await coordinator.runOne(), SyncRunResult.uploaded);
    expect(publications, 2);
    final completed = (await _subtitleOperations(database)).single;
    expect(completed.read<String>('op_id'), opId);
    expect(completed.read<String>('state'), 'completed');
    expect(await coordinator.runOne(), SyncRunResult.idle);
  });

  test(
    'a subtitle edit during publication waits for its own lease and consent',
    () async {
      final material = (await materials.listMaterials()).single;
      final started = Completer<void>();
      final resume = Completer<void>();
      var publications = 0;
      coordinator = makeCoordinator(
        publishSubtitles: (id) async {
          publications++;
          if (publications == 1) {
            started.complete();
            await resume.future;
            throw const SyncFailure(
              SyncFailureKind.permissionDenied,
              'consent_required',
            );
          }
          final tracks = await materials.listSubtitleTracks(id);
          expect(
            tracks.singleWhere((track) => track.isSelected).cues.single.text,
            'Edited',
          );
        },
      );
      await _importSubtitle(material, materials, 'Original');
      now = DateTime.now().toUtc().add(const Duration(seconds: 1));
      expect(await coordinator.runOne(), SyncRunResult.uploaded);
      final publishing = coordinator.runOne();
      await started.future;
      await _importSubtitle(material, materials, 'Edited');
      now = DateTime.now().toUtc().add(const Duration(seconds: 1));
      expect(await coordinator.runOne(), SyncRunResult.idle);
      resume.complete();
      expect(await publishing, SyncRunResult.waitingForConsent);
      expect(
        (await _subtitleOperations(database))
            .every((row) => row.read<int>('attempts') == 0),
        isTrue,
      );
      expect(await coordinator.runOne(), SyncRunResult.uploaded);
      expect(await coordinator.runOne(), SyncRunResult.idle);
      expect(publications, 2);
    },
  );
}

Future<void> _importSubtitle(
  LearningMaterial material,
  SqliteMaterialRepository repository,
  String text,
) async {
  await SubtitleImportService(repository: repository).importBytes(
    ownerId: material.ownerId,
    materialId: material.id,
    languageTag: 'en',
    sourceName: 'lesson.en.srt',
    bytes: '1\n00:00:00,000 --> 00:00:01,000\n$text'.codeUnits,
    manual: true,
  );
}

Future<List<QueryRow>> _subtitleOperations(LocalDatabase db) => db
    .customSelect("SELECT * FROM sync_outbox WHERE entity_type = 'subtitle'")
    .get();

Future<void> _importOne(
  SqliteMaterialRepository materials,
  AccountDatabaseService files,
  AccountScope scope,
) async {
  final importer = AudioImportService(
    repository: materials,
    mediaStore: AppMediaStore(storage: files, scope: scope),
  );
  await importer.importAudio(
    AudioImportSource(
      sourceKey: 'source-key',
      name: 'lesson.mp3',
      openRead: () async* {
        yield [1, 2];
        yield [3, 4];
      },
    ),
  );
}

Future<dynamic> _onlyOutboxRow(LocalDatabase database) async =>
    (await database.customSelect('SELECT * FROM sync_outbox').get()).single;

import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:english_learning_player/core/db/account_database_service.dart';
import 'package:english_learning_player/core/db/account_scope.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/core/files/app_media_store.dart';
import 'package:english_learning_player/core/sync/progress_policy.dart';
import 'package:english_learning_player/core/sync/sqlite_sync_outbox.dart';
import 'package:english_learning_player/core/sync/sync_contracts.dart';
import 'package:english_learning_player/features/library/data/sqlite_material_repository.dart';
import 'package:english_learning_player/features/library/domain/audio_import_source.dart';
import 'package:english_learning_player/features/library/services/audio_import_service.dart';
import 'package:english_learning_player/features/player/services/material_playback_loader.dart';
import 'package:english_learning_player/features/progress/data/sqlite_progress_repository.dart';
import 'package:english_learning_player/features/progress/services/progress_sync_coordinator.dart';
import 'package:english_learning_player/features/sync/services/cloud_material_download_service.dart';
import 'package:english_learning_player/features/sync/data/background_download_contracts.dart';
import 'package:english_learning_player/features/sync/services/cloud_sync_coordinator.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../fakes/fake_cloud_sync.dart';
import '../../fakes/fake_progress_ledger.dart';

void main() {
  // The two simulated devices use different files and executors.
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final scope = AccountScope('test-owner');
  final bytes = [1, 2, 3, 4];
  late Directory root;
  late AccountDatabaseService receiverFiles;
  late LocalDatabase receiverDb;
  late SqliteMaterialRepository receiver;
  late FakeSyncIdentityProvider session;
  late FakeSyncConsentProvider consent;
  late _DownloadTransport downloadTransport;
  late CloudMaterialDownloadService download;

  CloudMaterialMetadata metadata(
    String uid, {
    String mediaType = 'audio/mp4',
    List<int>? content,
    String assetId = 'asset',
  }) {
    final body = content ?? bytes;
    final digest = sha256.convert(body);
    return CloudMaterialMetadata(
      materialId: 'lesson',
      title: 'Synthetic lesson',
      assetId: assetId,
      sha256: digest.toString(),
      byteLength: body.length,
      mediaType: mediaType,
      storagePath: 'users/$uid/assets/$assetId/$digest',
      opId: 'fixture',
      payloadHash: digest.toString(),
    );
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('player-wp14-');
    receiverFiles = AccountDatabaseService(
      supportDirectory: Directory('${root.path}/receiver'),
    );
    receiverDb = await receiverFiles.open(scope);
    receiver = SqliteMaterialRepository(scope: scope, database: receiverDb);
    session = FakeSyncIdentityProvider(SyncIdentity(scope.ownerId));
    consent = FakeSyncConsentProvider();
    downloadTransport = _DownloadTransport(bytes);
    download = CloudMaterialDownloadService(
      scope: scope,
      identityProvider: session,
      consentProvider: consent,
      transport: downloadTransport,
      repository: receiver,
      mediaStore: AppMediaStore(storage: receiverFiles, scope: scope),
    );
  });

  tearDown(() async {
    await receiverDb.close();
    await root.delete(recursive: true);
  });

  test(
    'catalog-only audio streams and an explicit download takes precedence',
    () async {
      final cloud = metadata(scope.ownerId);
      final otherHash = sha256.convert([8, 9]).toString();
      final other = CloudMaterialMetadata(
        materialId: 'other-lesson',
        title: 'Other lesson',
        assetId: 'other-asset',
        sha256: otherHash,
        byteLength: 2,
        mediaType: 'audio/mp4',
        storagePath: 'users/${scope.ownerId}/assets/other-asset/$otherHash',
        opId: 'fixture',
        payloadHash: otherHash,
      );
      await receiver.replaceCloudCatalog([cloud, other]);
      expect(
        (await receiver.readCloudMaterial(cloud.materialId))?.sha256,
        cloud.sha256,
      );
      final material = (await receiver.listMaterials()).singleWhere(
        (item) => item.id == cloud.materialId,
      );
      expect(material.hasOfflineAudio, isFalse);
      final streamUri = Uri.parse('https://storage.example.test/lesson');
      var streamRequests = 0;
      final loader = MaterialPlaybackService(
        repository: receiver,
        storage: AppMediaStore(storage: receiverFiles, scope: scope),
        scope: scope,
        openStream: (id) async {
          expect(id, material.id);
          streamRequests++;
          return streamUri;
        },
      );
      expect((await loader.load(material)).source.uri, streamUri);
      expect(
        (await receiver.audioAssetForMaterial(material.id))?.relativePath,
        isEmpty,
      );
      expect(streamRequests, 1);

      await download.download(cloud);
      final cached = (await receiver.listMaterials()).singleWhere(
        (item) => item.hasOfflineAudio,
      );
      expect(cached.id, material.id);
      expect(cached.hasOfflineAudio, isTrue);
      expect((await loader.load(cached)).source.uri.scheme, 'file');
      expect(streamRequests, 1);

      final replacement = metadata(
        scope.ownerId,
        content: [4, 3, 2, 1],
        assetId: 'v2',
      );
      await receiver.replaceCloudCatalog([replacement]);
      final updated = (await receiver.listMaterials()).single;
      expect(updated.id, material.id);
      expect(updated.cloudAudioUpdateAvailable, isTrue);
      expect((await loader.load(updated)).source.uri, streamUri);
      expect(streamRequests, 2);
    },
  );

  test(
    'a verified change replaces cached audio under the same material ID',
    () async {
      final original = metadata(scope.ownerId);
      await download.download(original);
      final progress = SqliteProgressRepository(scope: scope, db: receiverDb);
      await progress.recordCheckpoint(
        stream: (
          ownerId: scope.ownerId,
          materialId: original.materialId,
          deviceId: 'iphone',
          sessionId: 'before-refresh',
        ),
        positionMs: 2400,
        state: CheckpointState.paused,
        nowMs: 100,
      );
      final nextBytes = [5, 6, 7];
      final edition = metadata(
        scope.ownerId,
        content: nextBytes,
        assetId: 'new-asset',
      );
      downloadTransport.bytes = nextBytes;
      downloadTransport.currentHash = original.sha256;
      await expectLater(
        download.download(edition),
        throwsA(
          isA<SyncFailure>().having(
            (error) => error.code,
            'code',
            'cloud_audio_changed_during_download',
          ),
        ),
      );
      expect(
        (await receiver.listMaterials()).single.audioSha256,
        original.sha256,
      );

      downloadTransport.currentHash = edition.sha256;
      await download.download(edition);
      final material = (await receiver.listMaterials()).single;
      expect(material.id, original.materialId);
      expect(material.audioSha256, edition.sha256);
      expect(await progress.resumePosition(material.id), 2400);
      final asset = (await receiver.audioAssetForMaterial(material.id))!;
      final file = receiverFiles.resolveMediaFile(scope, asset.relativePath);
      expect(await file.readAsBytes(), nextBytes);
    },
  );

  test('uploaded material opens in the second profile with the same confirmed progress', () async {
    final sourceFiles = AccountDatabaseService(
      supportDirectory: Directory('${root.path}/mac'),
    );
    final sourceDb = await sourceFiles.open(scope);
    addTearDown(sourceDb.close);
    final source = SqliteMaterialRepository(scope: scope, database: sourceDb);
    final material =
        (await AudioImportService(
              repository: source,
              mediaStore: AppMediaStore(storage: sourceFiles, scope: scope),
            ).importAudio(
              AudioImportSource(
                sourceKey: 'synthetic-source',
                name: 'lesson.m4a',
                openRead: () => Stream.value(bytes),
              ),
            ))
            .material;
    final upload = FakeCloudSyncTransport();
    upload.afterUpload = () async {
      final asset = (await source.audioAssetForMaterial(material.id))!;
      downloadTransport.bytes = await sourceFiles
          .resolveMediaFile(scope, asset.relativePath)
          .readAsBytes();
    };
    expect(
      await CloudSyncCoordinator(
        scope: scope,
        identityProvider: session,
        consentProvider: consent,
        outbox: SqliteSyncOutbox(scope: scope, db: sourceDb),
        materials: source,
        mediaStore: AppMediaStore(storage: sourceFiles, scope: scope),
        transport: upload,
      ).runOne(),
      SyncRunResult.uploaded,
    );

    final sourceProgress = SqliteProgressRepository(scope: scope, db: sourceDb);
    final ledger = FakeProgressLedger();
    final now = DateTime.now().toUtc();
    await sourceProgress.recordCheckpoint(
      stream: (
        ownerId: scope.ownerId,
        materialId: material.id,
        deviceId: 'mac',
        sessionId: 'played',
      ),
      positionMs: 2000,
      state: CheckpointState.paused,
      nowMs: now.millisecondsSinceEpoch,
    );
    expect(
      await ProgressSyncCoordinator(
        scope: scope,
        repository: sourceProgress,
        identityProvider: session,
        consentProvider: consent,
        transport: ledger,
        clock: () => now,
        random: () => 0.5,
      ).runOne(),
      ProgressSyncRunResult.committed,
    );

    final descriptor = upload.lastMaterialMetadata!;
    final cached = await download.download(descriptor);
    expect((await download.download(descriptor)).id, material.id);
    expect((await receiver.listMaterials()).single.id, material.id);
    expect(
      await receiverDb.customSelect('SELECT * FROM sync_outbox').get(),
      isEmpty,
    );

    final bundle = await MaterialPlaybackService(
      repository: receiver,
      storage: AppMediaStore(storage: receiverFiles, scope: scope),
      scope: scope,
    ).load(cached);
    expect(await File.fromUri(bundle.source.uri).readAsBytes(), bytes);

    final receiverProgress = SqliteProgressRepository(
      scope: scope,
      db: receiverDb,
    );
    final canonical = ledger.canonicals.values.single;
    await receiverProgress.mergeRemoteCanonical(
      checkpoint: canonical.checkpoint,
      revision: canonical.revision,
      nowMs: now.millisecondsSinceEpoch,
    );
    expect(
      (await receiverProgress.canonical(bundle.material.id))
          ?.checkpoint
          .positionMs,
      2000,
    );
  });

  test('WebM material metadata downloads into a WebM private copy', () async {
    final descriptor = metadata(scope.ownerId, mediaType: 'video/webm');

    final material = await download.download(descriptor);
    final asset = (await receiver.audioAssetForMaterial(material.id))!;

    expect(asset.mediaType, 'video/webm');
    expect(asset.relativePath, endsWith('.webm'));
    expect(
      await receiverDb.customSelect('PRAGMA foreign_key_check').get(),
      isEmpty,
    );
  });

  test('wrong owner path or absent consent prevents a download', () async {
    await expectLater(
      download.download(metadata('other')),
      throwsA(isA<SyncFailure>()),
    );
    consent.enabled = false;
    await expectLater(
      download.download(metadata(scope.ownerId)),
      throwsA(isA<SyncFailure>()),
    );
    expect(downloadTransport.requests, 0);
  });

  test('corruption and account change leave no published cache', () async {
    downloadTransport.bytes = [9, 9, 9, 9];
    await expectLater(
      download.download(metadata(scope.ownerId)),
      throwsA(
        isA<SyncFailure>().having(
          (error) => error.code,
          'code',
          'download_integrity_mismatch',
        ),
      ),
    );
    downloadTransport
      ..bytes = bytes
      ..afterBytes = () => session.identity = const SyncIdentity('other');
    await expectLater(
      download.download(metadata(scope.ownerId)),
      throwsA(
        isA<SyncFailure>().having(
          (error) => error.code,
          'code',
          'account_changed',
        ),
      ),
    );
    expect(await receiver.listMaterials(), isEmpty);
    expect(await receiverFiles.mediaDirectory(scope).list().toList(), isEmpty);
  });

  test(
    'native download staging is verified then removed after local publish',
    () async {
      final fileBytes = List<int>.from(bytes);
      final staged = _StagedDownload(fileBytes);
      final port = _FakeBackgroundDownloadPort(staged);
      final transport = _BackgroundDownloadTransport(downloadTransport);
      final nativeDownload = CloudMaterialDownloadService(
        scope: scope,
        identityProvider: session,
        consentProvider: consent,
        transport: transport,
        repository: receiver,
        mediaStore: AppMediaStore(storage: receiverFiles, scope: scope),
        backgroundDownloads: port,
      );

      final material = await nativeDownload.download(metadata(scope.ownerId));

      expect(material.id, 'lesson');
      expect(port.requests, 1);
      expect(transport.reads, 0);
      expect(staged.disposed, isTrue);
      expect(port.lastRequest?.group, 'owner-cloud-group');
      expect(port.lastRequest?.url.host, 'storage.example.test');
      expect(
        port.lastRequest?.headers['Authorization'],
        'Firebase short-lived',
      );
    },
  );

  test(
    'native download staging is discarded when account changes mid-copy',
    () async {
      final staged = _StagedDownload(
        bytes,
        afterRead: () {
          session.identity = const SyncIdentity('different-account');
        },
      );
      final nativeDownload = CloudMaterialDownloadService(
        scope: scope,
        identityProvider: session,
        consentProvider: consent,
        transport: _BackgroundDownloadTransport(downloadTransport),
        repository: receiver,
        mediaStore: AppMediaStore(storage: receiverFiles, scope: scope),
        backgroundDownloads: _FakeBackgroundDownloadPort(staged),
      );

      await expectLater(
        nativeDownload.download(metadata(scope.ownerId)),
        throwsA(isA<SyncFailure>()),
      );
      expect(staged.disposed, isTrue);
      expect(await receiver.listMaterials(), isEmpty);
    },
  );

  test(
    'oversized native response is bounded and staging is discarded',
    () async {
      final staged = _StagedDownload([...bytes, 5]);
      final nativeDownload = CloudMaterialDownloadService(
        scope: scope,
        identityProvider: session,
        consentProvider: consent,
        transport: _BackgroundDownloadTransport(downloadTransport),
        repository: receiver,
        mediaStore: AppMediaStore(storage: receiverFiles, scope: scope),
        backgroundDownloads: _FakeBackgroundDownloadPort(staged),
      );

      await expectLater(
        nativeDownload.download(metadata(scope.ownerId)),
        throwsA(
          isA<SyncFailure>().having(
            (error) => error.code,
            'code',
            'download_integrity_mismatch',
          ),
        ),
      );
      expect(staged.disposed, isTrue);
      expect(await receiver.listMaterials(), isEmpty);
    },
  );
}

final class _DownloadTransport
    implements CloudMaterialDownloadTransport, CloudMaterialVersionReader {
  _DownloadTransport(this.bytes);
  String? currentHash;

  @override
  Future<bool> isCurrentAudio(
    String uid,
    CloudMaterialMetadata metadata,
  ) async => currentHash == null || currentHash == metadata.sha256;

  List<int> bytes;
  void Function()? afterBytes;
  int requests = 0;

  @override
  Stream<List<int>> readAudio({
    required String uid,
    required String storagePath,
  }) async* {
    requests++;
    yield bytes;
    afterBytes?.call();
  }
}

final class _BackgroundDownloadTransport
    implements
        CloudMaterialDownloadTransport,
        BackgroundCloudMaterialDownloadTransport {
  _BackgroundDownloadTransport(this.delegate);

  final _DownloadTransport delegate;
  int reads = 0;

  @override
  Future<BackgroundDownloadRequest> backgroundDownloadRequest({
    required String uid,
    required String materialId,
    required String sha256,
    required String extension,
    required String storagePath,
  }) async => BackgroundDownloadRequest(
    taskId: 'stable-task-id',
    group: 'owner-cloud-group',
    url: Uri.https('storage.example.test', '/$storagePath'),
    headers: const {'Authorization': 'Firebase short-lived'},
    filename: 'asset.$extension',
    directory: 'pending/$uid',
  );

  @override
  Stream<List<int>> readAudio({
    required String uid,
    required String storagePath,
  }) {
    reads++;
    return delegate.readAudio(uid: uid, storagePath: storagePath);
  }
}

final class _FakeBackgroundDownloadPort implements BackgroundDownloadPort {
  _FakeBackgroundDownloadPort(this.staged);

  final _StagedDownload staged;
  int requests = 0;
  BackgroundDownloadRequest? lastRequest;

  @override
  Future<BackgroundDownloadedFile> download(
    BackgroundDownloadRequest request, {
    void Function(double progress)? onProgress,
  }) async {
    requests++;
    lastRequest = request;
    onProgress?.call(1);
    return staged;
  }

  @override
  Future<void> cancelOwner(String ownerUid) async {}
}

final class _StagedDownload implements BackgroundDownloadedFile {
  _StagedDownload(this.bytes, {this.afterRead});

  final List<int> bytes;
  final void Function()? afterRead;
  bool disposed = false;

  @override
  Stream<List<int>> openRead() async* {
    yield bytes;
    afterRead?.call();
  }

  @override
  Future<void> dispose() async => disposed = true;
}

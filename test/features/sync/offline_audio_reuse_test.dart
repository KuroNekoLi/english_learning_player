import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:english_learning_player/core/db/account_database_service.dart';
import 'package:english_learning_player/core/account/account_scope.dart';
import 'package:english_learning_player/core/files/app_media_store.dart';
import 'package:english_learning_player/core/sync/sync_contracts.dart';
import 'package:english_learning_player/features/library/data/sqlite_material_repository.dart';
import 'package:english_learning_player/features/sync/services/cloud_material_download_service.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../fakes/fake_cloud_sync.dart';

final class _CountingAudioTransport implements CloudMaterialDownloadTransport {
  int requests = 0;
  @override
  Stream<List<int>> readAudio({
    required String uid,
    required String storagePath,
  }) async* {
    requests++;
    yield [1, 2, 3, 4];
  }
}

void main() {
  test('reuse verified audio without remote reads, reject corrupted and missing files', () async {
    final scope = AccountScope('test-owner');
    final root = await Directory.systemTemp.createTemp('elp-audio-reuse-');
    final files = AccountDatabaseService(supportDirectory: root);
    final db = await files.open(scope);
    try {
      final repo = SqliteMaterialRepository(scope: scope, database: db);
      final media = AppMediaStore(storage: files, scope: scope);
      final digest = sha256.convert([1, 2, 3, 4]).toString();
      final cloud = CloudMaterialMetadata(
        materialId: 'lesson',
        title: 'Synthetic lesson',
        assetId: 'asset',
        sha256: digest,
        byteLength: 4,
        mediaType: 'audio/mp4',
        storagePath: 'users/${scope.ownerId}/assets/asset/$digest',
        opId: 'fixture',
        payloadHash: digest,
      );
      final transport = _CountingAudioTransport();
      final download = CloudMaterialDownloadService(
        scope: scope,
        identityProvider: FakeSyncIdentityProvider(SyncIdentity(scope.ownerId)),
        consentProvider: FakeSyncConsentProvider(),
        transport: transport,
        repository: repo,
        mediaStore: media,
      );
      await repo.replaceCloudCatalog([cloud]);
      await download.download(cloud);
      final asset = (await repo.audioAssetForMaterial(cloud.materialId))!;
      expect(await download.reuseOfflineAudio(cloud, asset), true);
      expect(transport.requests, 1);
      final ref = (await media.open(asset.relativePath))!;
      final file = File.fromUri(ref.uri);
      await ref.release?.call();
      await file.writeAsBytes([4, 3, 2, 1], flush: true);
      expect(await download.reuseOfflineAudio(cloud, asset), false);
      await file.delete();
      expect(await download.reuseOfflineAudio(cloud, asset), false);
      expect(transport.requests, 1);
    } finally {
      await db.close();
      await root.delete(recursive: true);
    }
  });
}

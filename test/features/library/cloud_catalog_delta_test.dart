import 'package:drift/native.dart';
import 'package:english_learning_player/core/account/account_scope.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/core/sync/sync_contracts.dart';
import 'package:english_learning_player/features/library/data/sqlite_material_repository.dart';
import 'package:english_learning_player/features/library/domain/material_repository.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late LocalDatabase database;
  late SqliteMaterialRepository repository;

  setUp(() {
    database = LocalDatabase(NativeDatabase.memory());
    repository = SqliteMaterialRepository(
      scope: AccountScope('catalog-owner'),
      database: database,
    );
  });

  tearDown(() => database.close());

  CloudMaterialMetadata item(String id, String title, String sha) =>
      CloudMaterialMetadata(
        materialId: id,
        title: title,
        assetId: 'asset-$id',
        sha256: sha,
        byteLength: 10,
        mediaType: 'audio/mp4',
        storagePath: 'users/catalog-owner/assets/asset-$id/$sha',
        opId: 'op-$id',
        payloadHash: 'f' * 64,
      );

  test('publication metadata survives a metadata-only catalog delta', () async {
    final old = item('one', 'First', 'a' * 64);
    await repository.upsertCloudMaterialDelta(old);
    final fields = old.toFirestoreDocument('catalog-owner');
    fields.addAll({
      'publishedAt': '2026-12-06T12:00:00Z',
      'publishedAtPrecision': 'estimated',
      'sourceChannelId': 'bbc-channel',
      'sourceChannelName': 'BBC News',
    });
    final updated = CloudMaterialMetadata.fromDocument('catalog-owner', fields);
    expect(await repository.upsertCloudMaterialDelta(updated), isTrue);
    expect(await repository.upsertCloudMaterialDelta(updated), isFalse);
    final lesson = (await repository.listMaterials()).single;
    expect(lesson.publishedAt, DateTime.utc(2026, 12, 6, 12));
    expect(lesson.sourceChannelName, 'BBC News');
    expect(lesson.publishedAtPrecision, 'estimated');
  });

  test(
    'single material changes update one catalog entry and no-op skips writes',
    () async {
      final first = item('one', 'First', 'a' * 64);
      final second = item('two', 'Second', 'b' * 64);
      expect(await repository.upsertCloudMaterialDelta(first), isTrue);
      expect(await repository.upsertCloudMaterialDelta(second), isTrue);
      expect(await repository.upsertCloudMaterialDelta(first), isFalse);

      final changed = item('one', 'First renamed', 'a' * 64);
      expect(await repository.upsertCloudMaterialDelta(changed), isTrue);
      expect(
        (await repository.readCloudMaterial('one'))?.title,
        'First renamed',
      );
      expect((await repository.readCloudMaterial('two'))?.title, 'Second');
    },
  );

  test(
    'mirror import reuses older complete cloud material without upload',
    () async {
      const canonical = 'bbc_cPjPv7L4mRU';
      final audioHash = 'a' * 64;
      await repository.upsertCloudMaterialDelta(
        item(canonical, 'BBC title', audioHash),
      );
      await repository.upsertCloudMaterialDelta(
        item('incomplete-copy', 'New copy', audioHash),
      );
      await database.customStatement(
        "UPDATE materials SET created_at_ms=1 WHERE id=?",
        [canonical],
      );
      await database.customStatement(
        "UPDATE materials SET created_at_ms=2 WHERE id=?",
        ['incomplete-copy'],
      );
      for (final entry in [
        ('subtitles', '$canonical:en'),
        ('subtitles', '$canonical:zh-TW'),
        ('learning', canonical),
      ]) {
        await database.customStatement(
          'INSERT INTO sync_v2_manifest_catalog(owner_id,scope,entity_id,payload_json) VALUES(?,?,?,?)',
          ['catalog-owner', entry.$1, entry.$2, '{}'],
        );
      }
      final imported = await repository.insertAudio(
        asset: StoredAudioAsset(
          id: 'mirror-asset',
          sha256: audioHash,
          byteLength: 10,
          mediaType: 'audio/mp4',
          relativePath: 'mirror.m4a',
        ),
        sourceKey: 'mirror-path',
        title: 'Renamed audio',
        materialId: 'new-uuid',
        createdAt: DateTime.utc(2026, 12, 7),
      );
      expect(imported.wasDuplicate, isTrue);
      expect(imported.material.id, canonical);
      expect(await repository.readCloudMaterial(canonical), isNotNull);
      expect(
        await database
            .customSelect(
              "SELECT * FROM sync_outbox WHERE entity_type='material'",
            )
            .get(),
        isEmpty,
      );
      expect(
        (await repository.listMaterials()).any(
          (material) => material.id == 'new-uuid',
        ),
        isFalse,
      );
      final changed = await repository.replaceAudioFromSource(
        asset: StoredAudioAsset(
          id: 'new-asset',
          sha256: 'b' * 64,
          byteLength: 10,
          mediaType: 'audio/mp4',
          relativePath: 'new.m4a',
        ),
        sourceKey: 'mirror-path',
        materialId: canonical,
        sourceFileName: 'Renamed audio.m4a',
        updatedAt: DateTime.utc(2026, 12, 8),
      );
      expect(changed.id, isNot(canonical));
      expect(
        (await repository.audioAssetForMaterial(canonical))?.sha256,
        audioHash,
      );
    },
  );

  test(
    'remote deletion removes only cloud membership and is idempotent',
    () async {
      await repository.upsertCloudMaterialDelta(item('one', 'First', 'a' * 64));
      await repository.upsertCloudMaterialDelta(
        item('two', 'Second', 'b' * 64),
      );

      expect(await repository.removeCloudMaterialDelta('one'), isTrue);
      expect(await repository.removeCloudMaterialDelta('one'), isFalse);
      expect(await repository.readCloudMaterial('one'), isNull);
      expect((await repository.readCloudMaterial('two'))?.title, 'Second');
    },
  );
}

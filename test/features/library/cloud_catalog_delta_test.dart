import 'package:drift/native.dart';
import 'package:english_learning_player/core/db/account_scope.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/core/sync/sync_contracts.dart';
import 'package:english_learning_player/features/library/data/sqlite_material_repository.dart';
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

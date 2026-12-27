// ignore_for_file: avoid_print
// WP-33 baseline: measures the current local full-catalog replacement path.
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:english_learning_player/core/account/account_scope.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/core/sync/sync_contracts.dart';
import 'package:english_learning_player/features/library/data/sqlite_material_repository.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('WP-33 full catalog replacement baseline at target catalog sizes', () async {
    const owner = 'wp33-synthetic-owner';
    final results = <Map<String, Object>>[];

    for (final size in [100, 500, 1000, 5000, 10000]) {
      final catalog = List<CloudMaterialMetadata>.generate(size, (index) {
        final id = 'wp33-material-${index.toString().padLeft(5, '0')}';
        final digest = index.toRadixString(16).padLeft(64, '0');
        return CloudMaterialMetadata(
          materialId: id,
          title: 'Synthetic $index',
          assetId: 'wp33-asset-$index',
          sha256: digest,
          byteLength: 4 + index,
          mediaType: 'audio/mp4',
          storagePath: 'users/$owner/assets/wp33-asset-$index/$digest',
          opId: 'wp33-$index',
          payloadHash: digest,
        );
      }, growable: false);
      final samples = <double>[];
      for (var sample = 0; sample < 3; sample++) {
        final db = LocalDatabase(NativeDatabase.memory());
        try {
          final repository = SqliteMaterialRepository(
            scope: AccountScope(owner),
            database: db,
          );
          // Exclude one-time schema creation and warm-up from the timing.
          await db.customSelect('SELECT 1').get();
          final timer = Stopwatch()..start();
          await repository.replaceCloudCatalog(catalog);
          timer.stop();
          final count = await db
              .customSelect(
                'SELECT COUNT(*) AS total FROM cloud_material_catalog WHERE owner_id = ?',
                variables: [Variable.withString(owner)],
              )
              .getSingle();
          expect(count.read<int>('total'), size);
          samples.add(timer.elapsedMicroseconds / 1000);
        } finally {
          await db.close();
        }
      }
      samples.sort();
      results.add({
        'samples': samples,
        'medianMs': samples[1],
        'p95Ms': samples.last,
        'materials': size,
        // Production path performs 4 writes per unique remote material
        // (asset, material, sync-state, catalog) plus two table deletes.
        'knownSqlWriteStatements': 4 * size + 2,
        // _ensureAsset performs one lookup per material; the repository also
        // wraps the full replacement in one SQLite transaction.
        'knownSqlLookupStatements': size,
      });
    }

    print(
      'WP33_BASELINE ${jsonEncode({'kind': 'local SQLite integration; NativeDatabase.memory', 'synthesized': true, 'sampleCount': 3, 'p95Definition': 'nearest-rank; with 3 samples the maximum', 'runs': results})}',
    );
  }, timeout: const Timeout(Duration(minutes: 5)));
}

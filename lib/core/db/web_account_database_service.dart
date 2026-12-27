import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:drift/wasm.dart';
import 'package:web/web.dart' as web;

import 'account_database_opener.dart';
import '../account/account_scope.dart';
import 'local_database.dart';
import 'web_storage_policy.dart';

/// Opens the shared Drift schema using browser-managed persistent storage.
///
/// Callers must check [WebAccountDatabase.storageIsSafeForWrites] before
/// writing. Drift can fall back to modes without cross-tab coordination.
final class WebAccountDatabaseService
    implements AccountDatabaseOpener, AccountLocalDataResetter {
  const WebAccountDatabaseService();

  Future<WebAccountDatabase> open(AccountScope scope) async {
    final name = 'english_learning_player_${scope.storageKey}';
    final result = await WasmDatabase.open(
      databaseName: name,
      sqlite3Uri: Uri.base.resolve('sqlite3.wasm'),
      driftWorkerUri: Uri.base.resolve('drift_worker.dart.js'),
    );

    return WebAccountDatabase(
      database: LocalDatabase(result.resolvedExecutor),
      databaseName: name,
      chosenImplementation: result.chosenImplementation,
      missingFeatures: result.missingFeatures,
    );
  }

  @override
  Future<void> resetLocalData(AccountScope scope) async {
    final name = 'english_learning_player_${scope.storageKey}';
    final probed = await WasmDatabase.probe(
      databaseName: name,
      sqlite3Uri: Uri.base.resolve('sqlite3.wasm'),
      driftWorkerUri: Uri.base.resolve('drift_worker.dart.js'),
    );
    for (final database in probed.existingDatabases.where(
      (d) => d.$2 == name,
    )) {
      await probed.deleteDatabase(database);
    }
    final mediaName = 'elp_media_${scope.storageKey}';
    final storage = web.window.navigator.storage;
    if (storage.hasProperty('getDirectory'.toJS).toDart) {
      final root = await storage.getDirectory().toDart;
      // Create the empty directory if absent to make the operation repeatable.
      await root
          .getDirectoryHandle(
            mediaName,
            web.FileSystemGetDirectoryOptions(create: true),
          )
          .toDart;
      await root
          .removeEntry(mediaName, web.FileSystemRemoveOptions(recursive: true))
          .toDart;
    }
    final request = web.window.indexedDB.deleteDatabase(mediaName);
    final done = Completer<void>();
    request.onsuccess = ((web.Event _) {
      if (!done.isCompleted) done.complete();
    }).toJS;
    request.onerror = ((web.Event _) {
      if (!done.isCompleted) {
        done.completeError(StateError('IndexedDB reset failed.'));
      }
    }).toJS;
    // A blocked IndexedDB deletion cannot be cancelled. Keep the reset
    // gate closed until the request actually settles, otherwise a delayed
    // deletion could erase newly imported media after the user signs in.
    // The reset overlay asks the user to close other ELP tabs.
    await done.future;
  }

  @override
  Future<LocalDatabase> openDatabase(AccountScope scope) async {
    final result = await open(scope);
    if (!result.storageIsSafeForWrites) {
      await result.database.close();
      throw StateError(
        'Browser storage mode ${result.chosenImplementation.name} is not '
        'safe for persistent writes.',
      );
    }
    return result.database;
  }
}

final class WebAccountDatabase {
  const WebAccountDatabase({
    required this.database,
    required this.databaseName,
    required this.chosenImplementation,
    required this.missingFeatures,
  });

  final LocalDatabase database;
  final String databaseName;
  final WasmStorageImplementation chosenImplementation;
  final Set<MissingBrowserFeature> missingFeatures;

  bool get storageIsSafeForWrites =>
      webStorageModeAllowsWrites(chosenImplementation.name);
}

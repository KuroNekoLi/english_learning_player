import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Variable, driftRuntimeOptions;
import 'package:english_learning_player/core/db/account_database_service.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/features/learning_content/data/sqlite_learning_content_repository.dart';
import 'package:english_learning_player/features/learning_content/services/learning_sidecar_importer.dart';
import 'package:english_learning_player/core/platform/folder_access_gateway.dart';
import 'package:english_learning_player/core/files/app_media_store.dart';
import 'package:english_learning_player/features/bookmarks/data/sqlite_bookmark_repository.dart';
import 'package:english_learning_player/features/bookmarks/domain/bookmark.dart';
import 'package:english_learning_player/features/subtitles/data/sqlite_standalone_subtitle_file_store.dart';
import 'package:english_learning_player/features/library/data/sqlite_material_repository.dart';
import 'package:english_learning_player/features/library/data/sqlite_folder_import_choices.dart';
import 'package:english_learning_player/features/library/data/sqlite_library_folder_repository.dart';
import 'package:english_learning_player/core/files/audio_import_source.dart';
import 'package:english_learning_player/features/library/domain/folder_import_choice.dart';
import 'package:english_learning_player/features/library/services/audio_import_service.dart';
import 'package:english_learning_player/features/library/services/folder_import_reconciler.dart';
import 'package:english_learning_player/features/subtitles/services/subtitle_import_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:english_learning_player/core/platform/folder_access_gateway_provider.dart';
import 'package:english_learning_player/features/library/folder_source_view_model.dart';
import 'package:english_learning_player/core/db/account_database_providers.dart';
import 'package:english_learning_player/core/account/account_scope_providers.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory root;
  late Directory staging;
  late AccountDatabaseService storage;
  late AccountScope scope;
  late SqliteMaterialRepository materials;
  late LocalDatabase database;
  late _StagedFolderGateway gateway;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('elp-wp12-');
    staging = Directory('${root.path}/staging')..createSync();
    storage = AccountDatabaseService(supportDirectory: root);
    scope = AccountScope('wp12-user');
    database = await storage.open(scope);
    materials = SqliteMaterialRepository(scope: scope, database: database);
    gateway = _StagedFolderGateway(staging);
    addTearDown(gateway.changes.close);
  });

  tearDown(() async {
    await materials.close();
    await root.delete(recursive: true);
  });

  AudioImportService importer() => AudioImportService(
    repository: materials,
    mediaStore: AppMediaStore(storage: storage, scope: scope),
  );

  FolderImportReconciler reconciler({bool merge = false}) =>
      FolderImportReconciler(
        gateway: gateway,
        repository: materials,
        materials: materials,
        audioImporter: importer(),
        subtitleImporter: SubtitleImportService(repository: materials),
        standaloneSubtitles: SqliteStandaloneSubtitleFileStore(scope, database),
        ownerId: scope.ownerId,
        libraryFolders: merge
            ? SqliteLibraryFolderRepository(scope, database)
            : null,
        choiceRepository: merge
            ? SqliteFolderImportChoices(scope, database)
            : null,
      );

  Future<FolderReconciliationResult> scan({String source = 'source-a'}) async =>
      reconciler(merge: true).reconcileInventory(
        await gateway.scan('primary-icloud-source'),
        sourceFolderName: '英文學習',
        sourceIdentity: source,
      );

  Future<String> addManual(String name, List<int> bytes, String folder) async {
    final result = await importer().importAudio(
      AudioImportSource(
        sourceKey: 'manual-$folder-$name',
        name: name,
        openRead: () => Stream.value(bytes),
      ),
    );
    await SqliteLibraryFolderRepository(
      scope,
      database,
    ).addMaterial(folder, result.material.id);
    return result.material.id;
  }

  test(
    'T-LC-04 folder sidecars match directory and wait for ready sources',
    () async {
      final learning = SqliteLearningContentRepository(
        scope: scope,
        database: database,
      );
      final scanner = FolderImportReconciler(
        gateway: gateway,
        repository: materials,
        materials: materials,
        audioImporter: importer(),
        subtitleImporter: SubtitleImportService(repository: materials),
        standaloneSubtitles: SqliteStandaloneSubtitleFileStore(scope, database),
        ownerId: scope.ownerId,
        learningImporter: LearningSidecarImporter(learning),
      );
      final srt = File('test/fixtures/learning_content/synthetic.srt')
          .readAsBytesSync();
      final json = File(
        'test/fixtures/learning_content/synthetic.learning.json',
      ).readAsBytesSync();
      gateway.put('A/News.mp3', [1, 2, 3]);
      gateway.put('A/News.srt', srt);
      gateway.put('A/News.learning.json', json);
      gateway.put('B/News.mp3', [3, 2, 1]);
      gateway.put('C/News.learning.json', json);
      gateway.pendingPaths.add('A/News.learning.json');
      final first = await scanner.reconcile();
      expect(first.importedLearning, 0);
      expect(first.unmatchedLearning, 1);
      expect(first.pendingDownload, greaterThanOrEqualTo(1));
      gateway.pendingPaths.clear();
      final second = await scanner.reconcile();
      expect(second.importedLearning, 1);
      expect(second.learningFailures, 0);
      final sources = await materials.listFolderSources(
        'primary-icloud-source',
      );
      final id = sources
          .singleWhere((s) => s.relativePath == 'A/News.mp3')
          .materialId;
      final other = sources
          .singleWhere((s) => s.relativePath == 'B/News.mp3')
          .materialId;
      expect((await learning.current(id))!.canLocate, isTrue);
      expect(await learning.current(other), isNull);
      gateway.remove('A/News.learning.json');
      await scanner.reconcile();
      expect((await learning.current(id))!.canLocate, isTrue);
    },
  );

  test(
    'existing manual hierarchy and media IDs are reused when SRT arrives',
    () async {
      final folders = SqliteLibraryFolderRepository(scope, database);
      await folders.createFolder('英文學習', id: 'root');
      await folders.createFolder('娛樂與媒體', id: 'media', parentId: 'root');
      await folders.createFolder('娛樂與媒體', id: 'different-tree');
      final a = await addManual('A.mp3', [1, 2, 3], 'media');
      final b = await addManual('B.mp3', [4, 5, 6], 'media');
      await folders.renameMaterial(a, '保留我的教材標題');
      gateway.put('娛樂與媒體/A.mp3', [1, 2, 3]);
      gateway.put('娛樂與媒體/B.mp3', [4, 5, 6]);
      gateway.put('娛樂與媒體/A.en.srt', _srt('Hello'));

      final result = await scan();
      expect(result.conflicts, isEmpty);
      expect(result.importedAudio, 0);
      expect(result.duplicateAudio, 2);
      expect(result.importedSubtitles, 1);
      expect(await folders.materialIds('media'), {a, b});
      expect(await folders.materialIds('different-tree'), isEmpty);
      expect(await folders.listFolders(), hasLength(3));
      expect(await materials.listMaterials(), hasLength(2));
      expect(await materials.listSubtitleTracks(a), hasLength(1));
      expect(await materials.listSubtitleTracks(b), isEmpty);
      expect((await scan()).importedSubtitles, 0);
    },
  );

  test(
    'ambiguous folder choice survives v16 upgrade, reopen and source switch',
    () async {
      var folders = SqliteLibraryFolderRepository(scope, database);
      await folders.createFolder('英文學習', id: 'root');
      await folders.createFolder('娛樂與媒體', id: 'a', parentId: 'root');
      await folders.createFolder('娛樂與媒體', id: 'b', parentId: 'root');
      final existing = await addManual('Lesson.mp3', [1, 2, 3], 'b');
      gateway.put('娛樂與媒體/Lesson.mp3', [1, 2, 3]);
      await database.customStatement('DROP TABLE folder_import_choices');
      await database.customStatement('PRAGMA user_version = 16');
      await materials.close();
      database = await storage.open(scope);
      materials = SqliteMaterialRepository(scope: scope, database: database);
      final conflict = (await scan()).conflicts.single;
      expect(conflict.options.keys.toSet(), {'a', 'b'});
      expect(await materials.listMaterials(), hasLength(1));
      await SqliteFolderImportChoices(
        scope,
        database,
      ).remember(conflict.bindingId, conflict.key, 'b');
      await materials.close();
      database = await storage.open(scope);
      materials = SqliteMaterialRepository(scope: scope, database: database);
      folders = SqliteLibraryFolderRepository(scope, database);
      expect((await scan()).conflicts, isEmpty);
      expect(await folders.materialIds('b'), {existing});
      expect(await folders.materialIds('a'), isEmpty);
      expect(
        (await scan(source: 'source-b')).conflicts.single.options.keys,
        containsAll(['a', 'b']),
      );
      expect((await scan()).importedAudio, 0);
    },
  );

  test('same name with different content waits for a decision', () async {
    final folders = SqliteLibraryFolderRepository(scope, database);
    await folders.createFolder('英文學習', id: 'root');
    final previous = await addManual('Lesson.mp3', [1, 2, 3], 'root');
    gateway.put('Lesson.mp3', [4, 5, 6]);
    gateway.put('Lesson.en.srt', _srt('New version'));
    final conflict = (await scan()).conflicts.single;
    expect(conflict.isFolder, isFalse);
    expect(
      conflict.options.keys,
      containsAll([
        FolderImportConflict.skipMedia,
        FolderImportConflict.importSeparately,
      ]),
    );
    expect(await folders.materialIds('root'), {previous});
    expect(await materials.listSubtitleTracks(previous), isEmpty);

    await SqliteFolderImportChoices(scope, database).remember(
      conflict.bindingId,
      conflict.key,
      FolderImportConflict.importSeparately,
    );
    expect((await scan()).importedAudio, 1);
    final ids = await folders.materialIds('root');
    expect(ids, hasLength(2));
    expect(
      await materials.listSubtitleTracks(ids.difference({previous}).single),
      hasLength(1),
    );
    expect(await materials.listSubtitleTracks(previous), isEmpty);
    expect((await scan()).importedAudio, 0);
  });

  test(
    'changed iCloud audio replaces the existing material in place',
    () async {
      gateway.put('Talks/Lesson.mp3', [1, 2, 3]);
      expect((await scan()).importedAudio, 1);
      final original = (await materials.listMaterials()).single;
      final originalAsset = (await materials.audioAssetForMaterial(
        original.id,
      ))!;
      expect(original.audioSha256, originalAsset.sha256);

      gateway.put('Talks/Lesson.mp3', [4, 5, 6, 7]);
      final changed = await scan();
      final updated = (await materials.listMaterials()).single;
      final updatedAsset = (await materials.audioAssetForMaterial(updated.id))!;

      expect(changed.updatedAudio, 1);
      expect(changed.importedAudio, 0);
      expect(updated.id, original.id);
      expect(updated.title, original.title);
      expect(updatedAsset.sha256, isNot(originalAsset.sha256));
      expect(updatedAsset.byteLength, 4);
      expect(
        await database
            .customSelect(
              "SELECT state, payload_json FROM sync_outbox WHERE owner_id = ? AND entity_type = 'material' AND entity_id = ? AND state != 'completed'",
              variables: [
                Variable.withString(scope.ownerId),
                Variable.withString(original.id),
              ],
            )
            .get(),
        hasLength(1),
      );
      expect((await scan()).updatedAudio, 0);
    },
  );

  test(
    'a fresh source nests its first-level folders under the selected root',
    () async {
      gateway.put('娛樂與媒體/A.mp3', [1, 2, 3]);
      await scan();
      final folders = await SqliteLibraryFolderRepository(
        scope,
        database,
      ).listFolders();
      final root = folders.singleWhere((folder) => folder.title == '英文學習');
      final child = folders.singleWhere((folder) => folder.title == '娛樂與媒體');
      expect(child.parentId, root.id);
      expect(child.materialCount, 1);
    },
  );

  test(
    'an inventory from the offline profile cannot enter a signed-in account',
    () async {
      final container = ProviderContainer(
        overrides: [
          accountScopeProvider.overrideWithValue(scope),
          accountDatabaseServiceProvider.overrideWith((ref) async => storage),
          localDatabaseProvider.overrideWith((ref) async => database),
        ],
      );
      addTearDown(container.dispose);
      final reconcile = container.read(reconcileFolderInventoryProvider);
      await expectLater(
        reconcile(macFolderBindingId, const []),
        throwsStateError,
      );
      expect(await materials.listMaterials(), isEmpty);
      expect(
        await database.customSelect('SELECT * FROM sync_outbox').get(),
        isEmpty,
      );
    },
  );

  test(
    'restored grant and watcher import into the normal library and outbox',
    () async {
      gateway.put('A/Lesson.mp3', [1, 2, 3]);
      gateway.put('B/Lesson.mp3', [4, 5, 6]);
      final container = ProviderContainer(
        overrides: [
          folderAccessGatewayProvider.overrideWithValue(gateway),
          accountScopeProvider.overrideWithValue(scope),
          accountDatabaseServiceProvider.overrideWith((ref) async => storage),
          localDatabaseProvider.overrideWith((ref) async => database),
        ],
      );
      addTearDown(container.dispose);
      await usingState(
        container,
        () => container.read(folderSourceViewModelProvider),
      );
      expect(await materials.listMaterials(), hasLength(2));

      gateway.put('B/Lesson.en.srt', _srt('Second folder only'));
      final imported = usingState(container, gateway.notifyChange);
      await imported;
      final sources = await materials.listFolderSources(
        '$macFolderBindingId-${scope.storageKey}',
      );
      final a = sources.singleWhere((it) => it.relativePath.startsWith('A/'));
      final b = sources.singleWhere((it) => it.relativePath.startsWith('B/'));
      expect(await materials.listSubtitleTracks(a.materialId), isEmpty);
      expect(
        (await materials.listSubtitleTracks(b.materialId))
            .single
            .cues
            .single
            .text,
        'Second folder only\n',
      );
      expect(await staging.list().toList(), isEmpty);
      expect(
        await database
            .customSelect(
              "SELECT op_id FROM sync_outbox WHERE entity_type = 'material'",
            )
            .get(),
        hasLength(2),
      );
    },
  );

  test(
    'late subtitle is imported once and restored after database reopen',
    () async {
      gateway.put('Lesson.mp3', [1, 2, 3]);
      final first = await reconciler().reconcile();
      expect(first.importedAudio, 1);
      expect(first.importedSubtitles, 0);
      final materialId = (await materials.listMaterials()).single.id;
      final outboxCount = await database
          .customSelect(
            "SELECT COUNT(*) AS count FROM sync_outbox WHERE owner_id = ? AND entity_type = 'material'",
            variables: [Variable.withString(scope.ownerId)],
          )
          .getSingle();
      expect(outboxCount.read<int>('count'), 1);
      final playlistCount = await database
          .customSelect(
            'SELECT COUNT(*) AS count FROM playlist_entries WHERE owner_id = ?',
            variables: [Variable.withString(scope.ownerId)],
          )
          .getSingle();
      expect(playlistCount.read<int>('count'), 1);

      gateway.put('Lesson.en.srt', _srt('Hello'));
      gateway.put('Lesson.zh-TW.srt', _srt('你好'));
      final late = await reconciler().reconcile();
      expect(late.importedAudio, 0);
      expect(late.importedSubtitles, 2);
      expect(await materials.listSubtitleTracks(materialId), hasLength(2));
      expect(await SqliteStandaloneSubtitleFileStore(scope, database).listStandaloneSubtitleFiles(), hasLength(2));
      final rescan = await reconciler().reconcile();
      // Reconcile should be idempotent even for content-detected SRT files.
      expect(rescan.importedSubtitles, 0);

      await materials.close();
      materials = SqliteMaterialRepository(
        scope: scope,
        database: database = await storage.open(scope),
      );
      expect(await materials.listSubtitleTracks(materialId), hasLength(2));
      expect(await SqliteStandaloneSubtitleFileStore(scope, database).listStandaloneSubtitleFiles(), hasLength(2));
    },
  );

  test(
    'unmatched and malformed SRT files remain independent synced sources',
    () async {
      gateway.put('Talks/Week 1/lesson.mp3', [1, 2, 3]);
      final malformed = utf8.encode('not a valid subtitle but preserve me');
      gateway.put('Talks/Week 2/orphan.srt', malformed);

      final result = await reconciler().reconcile();
      final files = await SqliteStandaloneSubtitleFileStore(scope, database).listStandaloneSubtitleFiles();

      expect(result.importedAudio, 1);
      expect(files, hasLength(1));
      expect(files.single.relativePath, 'Talks/Week 2/orphan.srt');
      expect(files.single.originalBytes, malformed);
      expect(
        await database
            .customSelect(
              "SELECT COUNT(*) AS count FROM sync_outbox WHERE entity_type = 'standaloneSubtitle'",
            )
            .getSingle()
            .then((row) => row.read<int>('count')),
        1,
      );

      await reconciler().reconcile();
      expect(await SqliteStandaloneSubtitleFileStore(scope, database).listStandaloneSubtitleFiles(), hasLength(1));
      expect(
        await database
            .customSelect(
              "SELECT COUNT(*) AS count FROM sync_outbox WHERE entity_type = 'standaloneSubtitle'",
            )
            .getSingle()
            .then((row) => row.read<int>('count')),
        1,
      );
    },
  );

  test(
    'an exact-stem unlabelled bilingual SRT is auto-detected and preserved',
    () async {
      gateway.put('Lesson.mp3', [1, 2, 3]);
      final audio = await reconciler().reconcile();
      final materialId = (await materials.listMaterials()).single.id;
      expect(audio.importedAudio, 1);

      final subtitleBytes = utf8.encode(
        '1\n00:00:00,000 --> 00:00:01,000\nA clear sentence.\n清楚的一句話。\n',
      );
      gateway.put('Lesson.srt', subtitleBytes);

      final imported = await reconciler().reconcile();
      final tracks = await materials.listSubtitleTracks(materialId);

      expect(imported.importedSubtitles, 2);
      expect(tracks.map((track) => track.languageTag).toSet(), {'en', 'zh-TW'});
      expect(
        tracks.every(
          (track) =>
              track.originalBytes.length == subtitleBytes.length &&
              track.originalBytes.indexed.every(
                (entry) => entry.$2 == subtitleBytes[entry.$1],
              ),
        ),
        isTrue,
      );
      expect((await reconciler().reconcile()).importedSubtitles, 0);
      expect(await materials.listSubtitleTracks(materialId), hasLength(2));
    },
  );

  test('WebM source imports as a synced video media asset', () async {
    gateway.put('Lectures/Short lesson.webm', [9, 8, 7, 6]);

    final result = await reconciler().reconcile();
    final material = (await materials.listMaterials()).single;
    final asset = (await materials.audioAssetForMaterial(material.id))!;

    expect(result.importedAudio, 1);
    expect(asset.mediaType, 'video/webm');
    expect(asset.relativePath, endsWith('.webm'));
    expect(
      await database.customSelect('PRAGMA foreign_key_check').get(),
      isEmpty,
    );
  });

  test(
    'unique same-content rename reuses material; source removal keeps bookmark',
    () async {
      gateway.put('lesson.mp3', [4, 5, 6]);
      gateway.put('lesson.en.srt', _srt('A sentence'));
      await reconciler().reconcile();
      final material = (await materials.listMaterials()).single;
      final track = (await materials.listSubtitleTracks(material.id)).single;
      await SqliteBookmarkRepository(
        scope: scope,
        database: database,
      ).addBookmark(
        Bookmark(
          id: 'favorite-1',
          ownerId: scope.ownerId,
          materialId: material.id,
          anchor: BookmarkCueAnchor(
            trackId: track.id,
            trackRevision: track.revision,
            languageTag: track.languageTag,
            cueId: track.cues.single.id,
            cueText: track.cues.single.text,
            startMs: track.cues.single.startMs,
            endMs: track.cues.single.endMs,
          ),
          createdAt: DateTime.utc(2026),
        ),
      );

      gateway.remove('lesson.mp3');
      gateway.put('renamed.mp3', [4, 5, 6]);
      final rename = await reconciler().reconcile();
      expect(rename.renamedAudio, 1);
      expect(await materials.listMaterials(), hasLength(1));
      expect(
        (await materials.listFolderSources('primary-icloud-source'))
            .singleWhere((entry) => entry.relativePath == 'renamed.mp3')
            .materialId,
        material.id,
      );

      gateway.remove('renamed.mp3');
      final removed = await reconciler().reconcile();
      expect(removed.missingSourceEntries, 1);
      expect(await materials.listMaterials(), hasLength(1));
      expect(
        (await SqliteBookmarkRepository(
          scope: scope,
          database: database,
        ).listBookmarks()),
        hasLength(1),
      );
    },
  );

  test(
    'a deleted source material stays hidden after rescan and rename',
    () async {
      gateway.put('lesson.mp3', [1, 2, 3]);
      await reconciler().reconcile();
      final original = (await materials.listMaterials()).single;
      await SqliteLibraryFolderRepository(
        scope,
        database,
      ).deleteMaterial(original.id);
      expect((await reconciler().reconcile()).importedAudio, 0);
      gateway.remove('lesson.mp3');
      gateway.put('renamed.mp3', [1, 2, 3]);
      expect((await reconciler().reconcile()).importedAudio, 0);
      expect(await materials.listMaterials(), isEmpty);
      final sources = await materials.listFolderSources(
        'primary-icloud-source',
      );
      expect(
        sources.where((source) => source.present).single.materialId,
        original.id,
      );
    },
  );

  test(
    'identical audio from different paths reuses one learning material',
    () async {
      gateway.put('old-a.mp3', [7, 7]);
      gateway.put('old-b.mp3', [7, 7]);
      await reconciler().reconcile();
      gateway.remove('old-a.mp3');
      gateway.remove('old-b.mp3');
      gateway.put('newer.mp3', [7, 7]);
      final result = await reconciler().reconcile();
      expect(result.importedAudio, 0);
      expect(await materials.listMaterials(), hasLength(1));
    },
  );

  test('failed scan does not mark existing source as missing', () async {
    gateway.put('lesson.mp3', [6, 6, 6]);
    await reconciler().reconcile();
    gateway.failScan = true;
    await expectLater(
      reconciler().reconcile(),
      throwsA(isA<FolderAccessException>()),
    );
    final sources = await materials.listFolderSources('primary-icloud-source');
    expect(sources.single.present, isTrue);
  });

  test('pending iCloud download remains a present source', () async {
    gateway.put('lesson.mp3', [5, 4, 3]);
    await reconciler().reconcile();
    gateway.pendingPaths.add('lesson.mp3');
    final result = await reconciler().reconcile();
    expect(result.pendingDownload, 1);
    expect(result.missingSourceEntries, 0);
    expect(
      (await materials.listFolderSources('primary-icloud-source'))
          .single
          .present,
      isTrue,
    );
  });

  test('schema v5 upgrades without losing existing materials', () async {
    gateway.put('lesson.mp3', [3, 2, 1]);
    await reconciler().reconcile();
    final id = (await materials.listMaterials()).single.id;
    await database.customStatement('DROP TABLE folder_source_entries');
    await database.customStatement('DROP TABLE playlist_entries');
    await database.customStatement('DROP TABLE playlists');
    await database.customStatement('PRAGMA user_version = 5');
    await materials.close();
    materials = SqliteMaterialRepository(
      scope: scope,
      database: database = await storage.open(scope),
    );
    expect((await materials.listMaterials()).single.id, id);
    expect(await materials.listFolderSources('primary-icloud-source'), isEmpty);
  });
}

List<int> _srt(String text) =>
    '1\n00:00:01,000 --> 00:00:02,000\n$text\n'.codeUnits;

Future<void> usingState(
  ProviderContainer container,
  void Function() trigger,
) async {
  final settled = Completer<void>();
  var started = false;
  final listener = container.listen(folderSourceViewModelProvider, (_, next) {
    if (next.isBusy) started = true;
    if (started && !next.isBusy && !settled.isCompleted) settled.complete();
  }, fireImmediately: true);
  try {
    trigger();
    await settled.future.timeout(const Duration(seconds: 5));
    expect(container.read(folderSourceViewModelProvider).error, isNull);
  } finally {
    listener.close();
  }
}

final class _StagedFolderGateway implements FolderAccessGateway {
  _StagedFolderGateway(this.directory);

  final Directory directory;
  final Map<String, List<int>> contents = {};
  final Set<String> pendingPaths = {};
  final changes = StreamController<void>.broadcast();
  void notifyChange() => changes.add(null);
  bool failScan = false;

  void put(String path, List<int> bytes) => contents[path] = bytes;
  void remove(String path) => contents.remove(path);

  @override
  Future<FolderHandle?> pickFolder(String bindingId) async =>
      (bindingId: bindingId, displayLabel: 'fixture');
  @override
  Future<GrantStatus> restoreGrant(String bindingId) async => GrantStatus.valid;
  @override
  Future<List<FolderEntry>> scan(String bindingId) async {
    if (failScan) throw const FolderAccessException(FolderFailure.transientIo);
    return [
      for (final path in contents.keys)
        (
          relativePath: path,
          status: pendingPaths.contains(path)
              ? FolderEntryStatus.pendingDownload
              : FolderEntryStatus.available,
          byteLength: contents[path]!.length,
          modifiedAt: DateTime.utc(2026),
        ),
    ];
  }

  @override
  Stream<void> watch(String bindingId) => changes.stream;
  @override
  Future<Uri> stageFile(String bindingId, String relativePath) async {
    final bytes = contents[relativePath];
    if (bytes == null) {
      throw const FolderAccessException(FolderFailure.notFound);
    }
    final target = File(
      '${directory.path}/${Uri.encodeComponent(relativePath)}',
    );
    await target.writeAsBytes(bytes, flush: true);
    return target.uri;
  }

  @override
  Future<void> disconnect(String bindingId) async {}
}

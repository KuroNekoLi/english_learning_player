import 'dart:convert';

import '../../../core/sync/sync_contracts.dart';

final class AccountSnapshot {
  const AccountSnapshot({
    required this.schemaVersion,
    required this.epoch,
    required this.revision,
    required this.highWater,
    required this.folders,
    required this.materials,
    required this.standaloneSubtitles,
    required this.tombstones,
  });

  final int schemaVersion;
  final int epoch;
  final int revision;
  final int highWater;
  final List<Map<String, Object?>> folders;
  final List<Map<String, Object?>> materials;
  final List<Map<String, Object?>> standaloneSubtitles;
  final List<Map<String, Object?>> tombstones;

  factory AccountSnapshot.fromDocument(
    Map<String, Object?> document, {
    bool allowPartialHierarchy = false,
  }) {
    final schemaVersion = document['schemaVersion'];
    final epoch = document['epoch'];
    final revision = document['revision'];
    final highWater = document['highWater'];
    if (schemaVersion != 1 ||
        epoch is! int ||
        epoch < 1 ||
        revision is! int ||
        revision < 0 ||
        highWater != revision) {
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'invalid_account_snapshot',
      );
    }
    _onlyKeys(document, const {
      'schemaVersion',
      'epoch',
      'revision',
      'highWater',
      'folders',
      'materials',
      'standaloneSubtitles',
      'tombstones',
    });
    final folders = _records(document['folders']);
    final materials = _records(document['materials']);
    final standalone = _records(document['standaloneSubtitles']);
    final tombstones = _records(document['tombstones']);
    _validateRecords(
      folders,
      materials,
      standalone,
      tombstones,
      allowPartialHierarchy: allowPartialHierarchy,
    );
    return AccountSnapshot(
      schemaVersion: schemaVersion as int,
      epoch: epoch,
      revision: revision,
      highWater: highWater as int,
      folders: folders,
      materials: materials,
      standaloneSubtitles: standalone,
      tombstones: tombstones,
    );
  }

  static List<Map<String, Object?>> _records(Object? value) {
    if (value is! List) {
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'invalid_account_snapshot',
      );
    }
    final records = <Map<String, Object?>>[];
    for (final entry in value) {
      if (entry is! Map<String, Object?>) {
        throw const SyncFailure(
          SyncFailureKind.invalidData,
          'invalid_account_snapshot',
        );
      }
      records.add(Map.unmodifiable(entry));
    }
    return List.unmodifiable(records);
  }

  static void _validateRecords(
    List<Map<String, Object?>> folders,
    List<Map<String, Object?>> materials,
    List<Map<String, Object?>> standalone,
    List<Map<String, Object?>> tombstones, {
    required bool allowPartialHierarchy,
  }) {
    final ids = RegExp(r'^[A-Za-z0-9_-]{1,128}$');
    final hashes = RegExp(r'^[a-f0-9]{64}$');
    final folderIds = <String>{};
    for (final folder in folders) {
      _onlyKeys(folder, const {'id', 'name', 'parentId', 'libraryFields'});
      final id = folder['id'];
      final name = folder['name'];
      final parentId = folder['parentId'];
      if (id is! String ||
          !ids.hasMatch(id) ||
          !folderIds.add(id) ||
          name is! String ||
          name.trim().isEmpty ||
          utf8.encode(name).length > 1500 ||
          (parentId != null &&
              (parentId is! String || !ids.hasMatch(parentId)))) {
        _invalid();
      }
      _validateLibraryFields(folder['libraryFields'], const {
        'folderName',
        'folderParent',
      });
    }
    final materialIds = <String>{};
    for (final material in materials) {
      _onlyKeys(material, const {
        'id',
        'displayName',
        'sourceFileName',
        'publishedAt',
        'publishedAtPrecision',
        'sourceChannelId',
        'sourceChannelName',
        'assetId',
        'sha256',
        'byteLength',
        'mediaType',
        'storagePath',
        'revision',
        'folderIds',
        'libraryFields',
        'subtitleTracks',
        'learningManifest',
      });
      final id = material['id'];
      final title = material['displayName'];
      final assetId = material['assetId'];
      final hash = material['sha256'];
      final length = material['byteLength'];
      final mime = material['mediaType'];
      final storagePath = material['storagePath'];
      final revision = material['revision'];
      final source = material['sourceFileName'];
      for (final key in const [
        'publishedAt',
        'publishedAtPrecision',
        'sourceChannelId',
        'sourceChannelName',
      ]) {
        final value = material[key];
        if (value != null && (value is! String || value.length > 256)) {
          _invalid();
        }
      }
      final placements = material['folderIds'];
      final tracks = material['subtitleTracks'];
      if (id is! String ||
          !ids.hasMatch(id) ||
          !materialIds.add(id) ||
          title is! String ||
          title.trim().isEmpty ||
          utf8.encode(title).length > 1500 ||
          assetId is! String ||
          !ids.hasMatch(assetId) ||
          hash is! String ||
          !hashes.hasMatch(hash) ||
          length is! int ||
          length <= 0 ||
          mime is! String ||
          !const {'audio/mpeg', 'audio/mp4', 'video/webm'}.contains(mime) ||
          (storagePath != null &&
              (storagePath is! String ||
                  storagePath.isEmpty ||
                  utf8.encode(storagePath).length > 1024)) ||
          revision is! int ||
          revision < 0 ||
          (source != null &&
              (source is! String ||
                  source.isEmpty ||
                  utf8.encode(source).length > 1024)) ||
          placements is! List ||
          placements.any(
            (folder) => folder is! String || !ids.hasMatch(folder),
          ) ||
          tracks is! List) {
        _invalid();
      }
      _validateLibraryFields(material['libraryFields'], const {
        'materialTitle',
        'materialFolders',
      });
      final languages = <String>{};
      for (final value in tracks) {
        if (value is! Map<String, Object?>) _invalid();
        _onlyKeys(value, const {
          'languageTag',
          'sha256',
          'byteLength',
          'revision',
          'offsetMs',
          'cueProjection',
        });
        final language = value['languageTag'];
        final trackHash = value['sha256'];
        final byteLength = value['byteLength'];
        final trackRevision = value['revision'];
        final offset = value['offsetMs'];
        final projection = value['cueProjection'];
        if (language is! String ||
            language.isEmpty ||
            !languages.add(language) ||
            trackHash is! String ||
            !hashes.hasMatch(trackHash) ||
            byteLength is! int ||
            byteLength < 0 ||
            trackRevision is! int ||
            trackRevision < 0 ||
            (offset != null && offset is! int) ||
            (projection != null &&
                projection != 'original' &&
                projection != 'bilingual')) {
          _invalid();
        }
      }
      final learning = material['learningManifest'];
      if (learning != null) {
        if (learning is Map<String, Object?>) {
          _onlyKeys(learning, const {'documentId', 'sha256', 'byteLength'});
        }
        if (learning is! Map<String, Object?> ||
            learning['documentId'] is! String ||
            (learning['sha256'] is! String ||
                !hashes.hasMatch(learning['sha256'] as String)) ||
            learning['byteLength'] is! int ||
            (learning['byteLength'] as int) < 0) {
          _invalid();
        }
      }
    }
    for (final material in materials) {
      final placements = material['folderIds'] as List;
      if (!allowPartialHierarchy &&
          placements.any((id) => !folderIds.contains(id))) {
        _invalid();
      }
    }
    final standaloneIds = <String>{};
    for (final entry in standalone) {
      _onlyKeys(entry, const {
        'id',
        'bindingId',
        'relativePath',
        'sha256',
        'byteLength',
        'revision',
        'createdAtMs',
        'updatedAtMs',
      });
      final id = entry['id'];
      if (id is! String ||
          !ids.hasMatch(id) ||
          !standaloneIds.add(id) ||
          entry['bindingId'] is! String ||
          !ids.hasMatch(entry['bindingId'] as String) ||
          entry['relativePath'] is! String ||
          (entry['relativePath'] as String).isEmpty ||
          utf8.encode(entry['relativePath'] as String).length > 2048 ||
          !hashes.hasMatch(entry['sha256'] as String? ?? '') ||
          entry['byteLength'] is! int ||
          (entry['byteLength'] as int) < 0 ||
          entry['revision'] is! int ||
          (entry['revision'] as int) < 0 ||
          entry['createdAtMs'] is! int ||
          entry['updatedAtMs'] is! int) {
        _invalid();
      }
    }
    final tombstoneKeys = <String>{};
    for (final tombstone in tombstones) {
      _onlyKeys(tombstone, const {'scope', 'id', 'revision'});
      final scope = tombstone['scope'];
      final id = tombstone['id'];
      final revision = tombstone['revision'];
      final key = '$scope:$id';
      if (!const {
            'materials',
            'folders',
            'standaloneSubtitles',
            'subtitles',
            'learning',
          }.contains(scope) ||
          id is! String ||
          !ids.hasMatch(id) ||
          !tombstoneKeys.add(key) ||
          revision is! int ||
          revision < 0) {
        _invalid();
      }
    }
  }

  static void _validateLibraryFields(Object? value, Set<String> allowed) {
    if (value == null) return;
    if (value is! Map<String, Object?> ||
        value.keys.any((key) => !allowed.contains(key))) {
      _invalid();
    }
    for (final version in value.values) {
      if (version is Map<String, Object?>) {
        _onlyKeys(version, const {'revision', 'opId'});
      }
      if (version is! Map<String, Object?> ||
          version['revision'] is! int ||
          (version['revision'] as int) < 0 ||
          version['opId'] is! String ||
          (version['opId'] as String).isEmpty) {
        _invalid();
      }
    }
  }

  static void _onlyKeys(Map<String, Object?> value, Set<String> allowed) {
    if (value.keys.any((key) => !allowed.contains(key))) _invalid();
  }

  static Never _invalid() => throw const SyncFailure(
    SyncFailureKind.invalidData,
    'invalid_account_snapshot',
  );
}

abstract interface class AccountSnapshotTransport {
  Future<AccountSnapshot> fetch(String uid);
}

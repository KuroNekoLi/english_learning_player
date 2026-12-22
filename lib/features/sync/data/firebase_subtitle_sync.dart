import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';

import '../../../core/sync/sync_contracts.dart';
import '../../library/material_repository.dart';
import '../../library/domain/reconciliation_sidecars.dart';
import '../../subtitles/domain/bilingual_subtitle_splitter.dart';
import '../../subtitles/domain/srt_parser.dart';
import '../../subtitles/domain/subtitle_models.dart';
import 'firebase_documents.dart';
import 'firebase_storage_objects.dart';

/// The origin device publishes selected tracks; receiving devices cache copies.
final class FirebaseSubtitleSync {
  const FirebaseSubtitleSync({
    required this.uid,
    this.localOwnerUid,
    required this.documents,
    required this.objects,
    required this.repository,
    required this.consent,
  });

  static const maxBytes = 2 * 1024 * 1024;
  final String uid;
  final String? localOwnerUid;
  final FirebaseDocuments documents;
  final FirebaseStorageObjects objects;
  final CloudSubtitleCacheRepository repository;
  final SyncConsentProvider consent;

  List<String> _collection(String materialId, {bool isPlatform = false}) =>
      isPlatform
      ? ['platformCatalog', 'v1', 'materials', materialId, 'subtitleTracks']
      : ['users', uid, 'materials', materialId, 'subtitleTracks'];

  String _object(String materialId, String digest) =>
      'users/$uid/subtitles/$materialId/$digest';

  static bool _isValidPlatformSubtitlePath(
    String materialId,
    String digest,
    Object? path,
  ) {
    if (path is! String) return false;
    if (path == 'platform/subtitles/$materialId/$digest') return true;
    final parts = path.split('/');
    return parts.length == 5 &&
        parts[0] == 'users' &&
        RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(parts[1]) &&
        parts[2] == 'subtitles' &&
        parts[3] == materialId &&
        parts[4] == digest;
  }

  Future<void> publish(String materialId) async {
    await _checkConsent();
    final tracks = await repository.listSubtitleTracks(materialId);
    for (final track in tracks.where((item) => item.isSelected)) {
      final language = track.languageTag.toLowerCase();
      if (!RegExp(r'^(en|zh)(?:-[a-z0-9]{2,8})*$').hasMatch(language)) continue;
      final key = language.substring(0, 2);
      final bytes = track.originalBytes;
      if (bytes.isEmpty || bytes.length > maxBytes) _invalid();
      final digest = sha256.convert(bytes).toString();
      final object = _object(materialId, digest);
      final manifestPath = [..._collection(materialId), key];
      final projected = track.usesBilingualProjection;
      final manifest = {
        'schemaVersion': 1,
        'ownerId': uid,
        'materialId': materialId,
        'languageTag': language,
        'sha256': digest,
        'byteLength': bytes.length,
        'revision': track.revision,
        'offsetMs': track.offsetMs,
        'storagePath': object,
        'cueProjection': projected ? 'bilingual' : 'original',
      };
      final existing = await documents.readDocument(uid, manifestPath);
      if (existing != null &&
          manifest.entries.every(
            (field) => existing[field.key] == field.value,
          )) {
        continue;
      }
      await _checkConsent();
      await objects.putSubtitleObject(
        uid: uid,
        path: object,
        bytes: bytes,
        digest: digest,
      );
      await _verifiedRead(object, digest, bytes.length);
      await _checkConsent();
      await documents.writeDocument(uid, manifestPath, manifest);
    }
  }

  /// Merge only absent language slots. Never call the mutable publish path.
  /// Existing slots must match the exact bytes, timing and projected cues.
  Future<bool> reconcileTracks(
    String target,
    ReconciliationSidecars evidence,
  ) async {
    await _checkConsent();
    final before = await readVerifiedSnapshot(target);
    final existing = before?.tracks ?? const <SubtitleTrack>[];
    final missing = <SubtitleTrack>[];
    for (final track in evidence.tracks) {
      final found = existing
          .where(
            (t) => reconciliationLanguage(t) == reconciliationLanguage(track),
          )
          .singleOrNull;
      if (found == null) {
        missing.add(track);
      } else if (!sameReconciliationTrack(found, track)) {
        return false;
      }
    }
    if (evidence.learning != null &&
        existing.any(
          (b) => !evidence.tracks.any((a) => sameReconciliationTrack(a, b)),
        )) {
      return false;
    }
    if (missing.isNotEmpty) {
      // Legacy manifests infer bilingual projection from shared objects.
      // Adding a same-digest slot must not change an existing interpretation.
      for (final track in existing) {
        final digest = sha256.convert(track.originalBytes);
        if (missing.any((t) => sha256.convert(t.originalBytes) == digest)) {
          final manifest = await documents.readDocument(uid, [
            ..._collection(target),
            reconciliationLanguage(track),
          ]);
          if (manifest == null || manifest['cueProjection'] == null) {
            return false;
          }
        }
      }
      // Adding a new language may change learning anchors. Do not do that
      // automatically while any current learning manifest exists.
      if (await documents.readDocument(uid, [
            'users',
            uid,
            'materials',
            target,
            'learningDocuments',
            'current',
          ]) !=
          null) {
        return false;
      }
      final records = <({List<String> path, Map<String, Object> record})>[];
      for (final track in missing) {
        final bytes = track.originalBytes;
        if (bytes.isEmpty || bytes.length > maxBytes) _invalid();
        final digest = sha256.convert(bytes).toString();
        final path = _object(target, digest);
        final manifest = <String, Object>{
          'schemaVersion': 1,
          'ownerId': uid,
          'materialId': target,
          'languageTag': track.languageTag.toLowerCase(),
          'sha256': digest,
          'byteLength': bytes.length,
          'revision': track.revision,
          'offsetMs': track.offsetMs,
          'storagePath': path,
          'cueProjection': track.usesBilingualProjection
              ? 'bilingual'
              : 'original',
        };
        final parsed = await _readTrack(
          target,
          _source(target, manifest, [manifest]),
          bytes: bytes,
        );
        if (!sameReconciliationTrack(parsed, track)) return false;
        records.add((
          path: [..._collection(target), reconciliationLanguage(track)],
          record: manifest,
        ));
      }
      for (final entry in records) {
        final manifest = entry.record;
        final track = missing.singleWhere(
          (t) => reconciliationLanguage(t) == entry.path.last,
        );
        await _checkConsent();
        await objects.putSubtitleObject(
          uid: uid,
          path: manifest['storagePath'] as String,
          bytes: track.originalBytes,
          digest: manifest['sha256'] as String,
        );
        await _verifiedRead(
          manifest['storagePath'] as String,
          manifest['sha256'] as String,
          track.originalBytes.length,
        );
      }
      await _checkConsent();
      if (await documents.readDocument(uid, [
            'users',
            uid,
            'materials',
            target,
            'learningDocuments',
            'current',
          ]) !=
          null) {
        return false;
      }
      // All missing slots are created atomically; a concurrent publisher wins
      // instead of being overwritten. A failed commit leaves the alias intact.
      await documents.createDocuments(uid, records);
    }
    final after = await readVerifiedSnapshot(target);
    final tracks = after?.tracks ?? const <SubtitleTrack>[];
    return (evidence.learning == null ||
            tracks.length == evidence.tracks.length) &&
        [
          ...existing,
          ...evidence.tracks,
        ].every((a) => tracks.any((b) => sameReconciliationTrack(a, b)));
  }

  Future<void> download(
    String materialId, {
    void Function()? onDownload,
    bool isPlatform = false,
  }) async {
    await _checkConsent();
    final manifests = isPlatform
        ? await documents.listPlatformDocuments(
            _collection(materialId, isPlatform: true),
          )
        : await documents.listDocuments(uid, _collection(materialId));
    final tracks = await repository.listSubtitleTracks(materialId);
    final objectsByDigest = <String, Uint8List>{};
    for (final manifest in manifests) {
      final source = _source(
        materialId,
        manifest,
        manifests,
        isPlatform: isPlatform,
      );
      final cached = tracks.where((track) => track.id == source.id).firstOrNull;
      if (cached != null) {
        final languageKey = source.language.split('-').first;
        final hasObsoleteReplica = tracks.any(
          (track) =>
              track.id != source.id &&
              track.isDownloadedReplica &&
              track.languageTag.toLowerCase().split('-').first == languageKey,
        );
        if (hasObsoleteReplica &&
            await _isCurrentTrack(
              materialId,
              manifest,
              isPlatform: isPlatform,
            )) {
          await repository.saveDownloadedSubtitleTrack(cached);
        }
        continue;
      }
      if (tracks.any(
        (track) =>
            !track.isDownloadedReplica &&
            track.isSelected &&
            track.languageTag.toLowerCase() == source.language &&
            track.offsetMs == source.offsetMs &&
            sha256.convert(track.originalBytes).toString() == source.digest &&
            track.usesBilingualProjection == source.wantsProjection,
      )) {
        continue;
      }
      final bytes = objectsByDigest[source.digest] ??= await (() async {
        onDownload?.call();
        return isPlatform
            ? _verifiedPlatformRead(materialId, source.digest, source.size)
            : _verifiedRead(
                _object(materialId, source.digest),
                source.digest,
                source.size,
              );
      })();
      final track = await _readTrack(materialId, source, bytes: bytes);
      if (!await _isCurrentTrack(
        materialId,
        manifest,
        isPlatform: isPlatform,
      )) {
        continue;
      }
      await repository.saveDownloadedSubtitleTrack(track);
    }
  }

  /// Reads the current remote language slots without requiring an audio copy.
  Future<({String version, List<SubtitleTrack> tracks})?> readVerifiedSnapshot(
    String materialId, {
    String? knownVersion,
    bool previouslyVerified = false,
  }) async {
    await _checkConsent();
    final manifests = await documents.listDocuments(
      uid,
      _collection(materialId),
    );
    if (manifests.isEmpty && !previouslyVerified) return null;
    final sources = [
      for (final manifest in manifests)
        _source(materialId, manifest, manifests),
    ];
    final version = _version(sources);
    if (knownVersion == version) return null;
    final objects = <String, Uint8List>{};
    final tracks = <SubtitleTrack>[];
    for (final source in sources) {
      final bytes = objects[source.digest] ??= await _verifiedRead(
        _object(materialId, source.digest),
        source.digest,
        source.size,
      );
      tracks.add(await _readTrack(materialId, source, bytes: bytes));
    }
    await _checkConsent();
    final current = await documents.listDocuments(uid, _collection(materialId));
    if (version !=
        _version([
          for (final manifest in current)
            _source(materialId, manifest, current),
        ])) {
      throw const SyncFailure(
        SyncFailureKind.transient,
        'cloud_subtitle_changed_during_read',
      );
    }
    await _checkConsent();
    return (version: version, tracks: List<SubtitleTrack>.unmodifiable(tracks));
  }

  static String _version(List<_Source> sources) {
    final languages = sources
        .map((source) => source.language.split('-').first)
        .toSet();
    if (languages.length != sources.length) _invalid();
    final entries =
        sources
            .map((source) => '${source.id}:${source.size}:${source.projection}')
            .toList()
          ..sort();
    return sha256.convert(utf8.encode(entries.join('\n'))).toString();
  }

  _Source _source(
    String materialId,
    Map<String, Object> manifest,
    List<Map<String, Object>> manifests, {
    bool isPlatform = false,
  }) => _manifestSource(
    uid,
    materialId,
    manifest,
    manifests,
    isPlatform: isPlatform,
  );

  static _Source _manifestSource(
    String uid,
    String materialId,
    Map<String, Object> manifest,
    List<Map<String, Object>> manifests, {
    required bool isPlatform,
  }) {
    final rawLanguage = manifest['languageTag'];
    final language = rawLanguage is String ? rawLanguage.toLowerCase() : null;
    final digest = manifest['sha256'];
    final size = manifest['byteLength'];
    final revision = manifest['revision'];
    final offsetMs = manifest['offsetMs'];
    final projection = manifest['cueProjection'];
    final expectedOwner = isPlatform ? 'platform' : uid;
    final validStoragePath =
        digest is String &&
        (isPlatform
            ? _isValidPlatformSubtitlePath(
                materialId,
                digest,
                manifest['storagePath'],
              )
            : manifest['storagePath'] ==
                  'users/$uid/subtitles/$materialId/$digest');
    if (manifest['schemaVersion'] != 1 ||
        manifest['ownerId'] != expectedOwner ||
        manifest['materialId'] != materialId ||
        language is! String ||
        !RegExp(r'^(en|zh)(?:-[a-z0-9]{2,8})*$').hasMatch(language) ||
        digest is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest) ||
        !validStoragePath ||
        size is! int ||
        size <= 0 ||
        size > maxBytes ||
        revision is! int ||
        revision <= 0 ||
        offsetMs is! int ||
        (projection != null &&
            projection != 'original' &&
            projection != 'bilingual')) {
      _invalid();
    }
    // Older manifests shared the original object between both projected tracks.
    final wantsProjection =
        projection == 'bilingual' ||
        (projection == null &&
            manifests.any(
              (other) =>
                  other['languageTag'] is String &&
                  (other['languageTag'] as String)
                          .toLowerCase()
                          .split('-')
                          .first !=
                      language.split('-').first &&
                  other['sha256'] == digest,
            ));
    final id = const Uuid().v5(
      Namespace.url.value,
      'firebase-subtitle:$expectedOwner/$materialId/$language/$digest/$revision/$offsetMs'
      '${wantsProjection ? '/bilingual' : ''}',
    );
    return (
      language: language,
      digest: digest,
      size: size,
      revision: revision,
      offsetMs: offsetMs,
      projection: projection as String?,
      wantsProjection: wantsProjection,
      id: id,
    );
  }

  Future<SubtitleTrack> _readTrack(
    String materialId,
    _Source source, {
    Uint8List? bytes,
  }) async {
    final raw =
        bytes ??
        await _verifiedRead(
          _object(materialId, source.digest),
          source.digest,
          source.size,
        );
    return _parseTrack(localOwnerUid ?? uid, materialId, source, raw);
  }

  /// Read only the platform's verified editorial transcript for playback.
  /// This path publishes no data and does not opt the account into sync.
  static Future<List<SubtitleTrack>> readSharedTracks(
    FirebaseDocuments documents, {
    required String uid,
    required String ownerId,
    required String materialId,
    required String englishSha256,
  }) async {
    final path = [
      'platformCatalog',
      'v1',
      'materials',
      materialId,
      'subtitleTracks',
    ];
    final manifests = await documents.listPlatformDocuments(path);
    final sources = [
      for (final manifest in manifests)
        _manifestSource(uid, materialId, manifest, manifests, isPlatform: true),
    ];
    if (!sources.any(
      (s) => s.language.startsWith('en') && s.digest == englishSha256,
    )) {
      _invalid();
    }
    final objects = <String, Future<Uint8List>>{};
    final tracks = await Future.wait(
      sources.map((source) async {
        final bytes = await (objects[source.digest] ??= documents
            .readMaterialText(
              kind: 'subtitle',
              materialId: materialId,
              sha256: source.digest,
            ));
        return _parseTrack(
          ownerId,
          materialId,
          source,
          bytes,
        ).copyWith(isSelected: true);
      }),
    );
    final current = await documents.listPlatformDocuments(path);
    if (documents.session.uid != uid ||
        _version(sources) !=
            _version([
              for (final manifest in current)
                _manifestSource(
                  uid,
                  materialId,
                  manifest,
                  current,
                  isPlatform: true,
                ),
            ])) {
      throw const SyncFailure(
        SyncFailureKind.transient,
        'cloud_subtitle_changed_during_read',
      );
    }
    return tracks;
  }

  static SubtitleTrack _parseTrack(
    String ownerId,
    String materialId,
    _Source source,
    Uint8List raw,
  ) {
    if (raw.length != source.size) _invalid();
    final parsed = const SrtParser().parse(raw);
    if (parsed.cues.isEmpty) _invalid();
    final split = source.wantsProjection
        ? const BilingualSubtitleSplitter().split(parsed.cues)
        : null;
    if (source.projection == 'bilingual' && split == null) _invalid();
    final cues = split == null
        ? parsed.cues
        : source.language.startsWith('en')
        ? split.english
        : split.chinese;
    return SubtitleTrack(
      id: source.id,
      ownerId: ownerId,
      materialId: materialId,
      languageTag: source.language,
      sourceName: 'cloud-${source.language}.srt',
      originalBytes: raw,
      revision: source.revision,
      offsetMs: source.offsetMs,
      selectionMode: SubtitleSelectionMode.automatic,
      isSelected: false,
      cues: cues,
    );
  }

  Future<bool> _isCurrentTrack(
    String materialId,
    Map<String, Object> manifest, {
    bool isPlatform = false,
  }) async {
    final language = (manifest['languageTag'] as String).toLowerCase();
    await _checkConsent();
    final path = [
      ..._collection(materialId, isPlatform: isPlatform),
      language.split('-').first,
    ];
    final current = isPlatform
        ? await documents.readPlatformDocument(path)
        : await documents.readDocument(uid, path);
    await _checkConsent();
    return current != null &&
        manifest.length == current.length &&
        manifest.entries.every((field) => current[field.key] == field.value);
  }

  Future<Uint8List> _verifiedPlatformRead(
    String materialId,
    String digest,
    int size,
  ) async {
    final bytes = await documents.readMaterialText(
      kind: 'subtitle',
      materialId: materialId,
      sha256: digest,
      scope: 'platform',
    );
    if (bytes.length != size || sha256.convert(bytes).toString() != digest) {
      _invalid();
    }
    return bytes;
  }

  Future<Uint8List> _verifiedRead(
    String object,
    String digest,
    int size,
  ) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in objects.readObject(uid, object)) {
      if (builder.length + chunk.length > size) _invalid();
      builder.add(chunk);
    }
    final bytes = builder.takeBytes();
    if (bytes.length != size || sha256.convert(bytes).toString() != digest) {
      _invalid();
    }
    return bytes;
  }

  Future<void> _checkConsent() async {
    if (!await consent.isCloudSyncEnabled(uid)) {
      throw const SyncFailure(
        SyncFailureKind.permissionDenied,
        'consent_required',
      );
    }
  }

  static Never _invalid() => throw const SyncFailure(
    SyncFailureKind.invalidData,
    'invalid_cloud_subtitle',
  );
}

typedef _Source = ({
  String language,
  String digest,
  int size,
  int revision,
  int offsetMs,
  String? projection,
  bool wantsProjection,
  String id,
});

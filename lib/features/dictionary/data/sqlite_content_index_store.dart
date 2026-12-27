import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/content/content_manifest.dart';
import '../../../core/content/content_ref.dart';
import '../../../core/account/account_scope.dart';
import '../../../core/db/local_database.dart';
import '../domain/dictionary_word_normalizer.dart';
import '../domain/word_occurrence.dart';

typedef ContentCacheHead = ({int generation, String? releaseId});

/// Local projection only. Trusted release events and cache grants must be
/// supplied by the future authoritative service, not by untrusted clients.
final class SqliteContentIndexStore {
  SqliteContentIndexStore(this.db, this.account, {required this.projectId}) {
    if (projectId.trim().isEmpty) throw ArgumentError('projectId');
  }
  final LocalDatabase db;
  final AccountScope account;
  final String projectId;
  String get _cache =>
      jsonEncode([projectId, account.ownerId, account.cloudUid]);
  List<String> _key(ContentRef ref) {
    if (ref.scope == ContentScope.private && ref.ownerId != account.cloudUid) {
      throw StateError('Foreign private content');
    }
    return [_cache, ref.scope.name, ref.ownerId ?? '', ref.materialId];
  }

  static const _where =
      'cache_key=? AND scope=? AND owner_key=? AND material_id=?';
  List<Variable<String>> _vars(List<String> values) =>
      values.map(Variable.withString).toList();

  Future<ContentCacheHead?> head(ContentRef ref) async {
    final row = await db
        .customSelect(
          'SELECT generation,release_id FROM content_cache_heads WHERE $_where',
          variables: _vars(_key(ref)),
        )
        .getSingleOrNull();
    return row == null
        ? null
        : (
            generation: row.read<int>('generation'),
            releaseId: row.readNullable<String>('release_id'),
          );
  }

  Future<String?> _digest(ContentRef ref) async {
    final row = await db
        .customSelect(
          'SELECT manifest_sha256 FROM content_cache_releases WHERE $_where AND release_id=?',
          variables: _vars([..._key(ref), ref.releaseId]),
        )
        .getSingleOrNull();
    return row?.read<String>('manifest_sha256');
  }

  Future<ContentManifest?> readCurrent(
    ContentRef ref, {
    required Set<ContentRef> platformGrants,
  }) async {
    final key = _key(ref);
    if (ref.scope == ContentScope.platform && !platformGrants.contains(ref)) {
      return null;
    }
    final row = await db.customSelect("""
      SELECT r.manifest_json,r.manifest_sha256 FROM content_cache_heads h
      JOIN content_cache_releases r USING(cache_key,scope,owner_key,material_id,release_id)
      WHERE h.cache_key=? AND h.scope=? AND h.owner_key=? AND h.material_id=? AND h.release_id=?
    """, variables: _vars([...key, ref.releaseId])).getSingleOrNull();
    if (row == null) return null;
    final manifest = ContentManifest.fromJson(
      row.read<String>('manifest_json'),
    );
    if (manifest.content != ref ||
        manifest.digest != row.read<String>('manifest_sha256')) {
      throw StateError('Corrupt content manifest');
    }
    return manifest;
  }

  /// Compare-and-swap local pointer; generation is from a trusted event.
  Future<void> applyRelease(
    ContentManifest manifest, {
    required int expectedGeneration,
    required int generation,
    required Iterable<WordOccurrence> occurrences,
  }) async {
    final ref = manifest.content, key = _key(ref);
    if (expectedGeneration < 0 || generation <= expectedGeneration) {
      throw ArgumentError('Invalid generation transition');
    }
    final postings = _validatePostings(manifest, occurrences);
    await db.transaction(() async {
      final current = await head(ref);
      final storedDigest = await _digest(ref);
      if (storedDigest != null && storedDigest != manifest.digest) {
        throw StateError('Immutable release mismatch');
      }
      if (current?.generation == generation &&
          current?.releaseId == ref.releaseId &&
          storedDigest == manifest.digest) {
        return;
      }
      if ((current?.generation ?? 0) != expectedGeneration) {
        throw StateError('Stale content generation');
      }
      if (storedDigest == null) {
        await db.customStatement(
          'INSERT INTO content_cache_releases VALUES(?,?,?,?,?,?,?)',
          [...key, ref.releaseId, manifest.digest, manifest.canonicalJson],
        );
      }
      await _replacePostings(key, postings);
      await _writeHead(key, generation, ref.releaseId);
    });
  }

  List<WordOccurrence> _validatePostings(
    ContentManifest manifest,
    Iterable<WordOccurrence> occurrences,
  ) {
    final transcripts = manifest.artifacts
        .where((a) => a.kind == 'transcript')
        .map((a) => a.sha256)
        .toSet();
    final unique = <Object, WordOccurrence>{};
    for (final p in occurrences) {
      if (p.content != manifest.content ||
          !transcripts.contains(p.transcriptSha256)) {
        throw const FormatException('Occurrence source mismatch');
      }
      final old = unique[p.key];
      if (old != null && (old.startMs != p.startMs || old.endMs != p.endMs)) {
        throw const FormatException('Conflicting occurrence range');
      }
      unique[p.key] = p;
    }
    return unique.values.toList(growable: false);
  }

  Future<void> _replacePostings(
    List<String> key,
    List<WordOccurrence> postings,
  ) async {
    await db.customStatement(
      'DELETE FROM content_cache_occurrences WHERE $_where',
      key,
    );
    for (final p in postings) {
      await db.customStatement(
        'INSERT INTO content_cache_occurrences VALUES(?,?,?,?,?,?,?,?,?,?)',
        [
          ...key,
          p.content.releaseId,
          p.transcriptSha256,
          p.lemma,
          p.segmentId,
          p.startMs,
          p.endMs,
        ],
      );
    }
  }

  Future<void> _writeHead(List<String> key, int generation, String? release) =>
      db.customStatement(
        """
      INSERT INTO content_cache_heads VALUES(?,?,?,?,?,?)
      ON CONFLICT(cache_key,scope,owner_key,material_id) DO UPDATE
      SET generation=excluded.generation,release_id=excluded.release_id
    """,
        [...key, generation, release],
      );

  /// Tombstone retains the generation to reject late release events.
  Future<void> remove(
    ContentRef ref, {
    required int expectedGeneration,
    required int generation,
  }) async {
    final key = _key(ref);
    if (expectedGeneration < 0 || generation <= expectedGeneration) {
      throw ArgumentError('Invalid generation transition');
    }
    await db.transaction(() async {
      final current = await head(ref);
      if (current?.generation == generation && current?.releaseId == null) {
        return;
      }
      if ((current?.generation ?? 0) != expectedGeneration) {
        throw StateError('Stale content generation');
      }
      await _replacePostings(key, []);
      await _writeHead(key, generation, null);
    });
  }

  Future<void> rebuild(
    ContentManifest manifest, {
    required int generation,
    required Iterable<WordOccurrence> occurrences,
  }) async {
    final key = _key(manifest.content);
    final postings = _validatePostings(manifest, occurrences);
    await db.transaction(() async {
      if (await head(manifest.content) !=
              (generation: generation, releaseId: manifest.content.releaseId) ||
          await _digest(manifest.content) != manifest.digest) {
        throw StateError('Stale rebuild');
      }
      await _replacePostings(key, postings);
    });
  }

  /// Exact release grants are supplied by trusted local authorization policy.
  /// Private rows are scoped to the bound account, not a lookup argument.
  Future<List<WordOccurrence>> lookup(
    String word, {
    required Set<ContentRef> platformGrants,
    int limit = 30,
    WordOccurrence? after,
  }) async {
    if (limit < 1 ||
        limit > 100 ||
        platformGrants.length > 100 ||
        platformGrants.any((ref) => ref.scope != ContentScope.platform)) {
      throw ArgumentError('Invalid lookup bounds or grants');
    }
    final lemma = normalizeOriginalContextWord(word);
    if (lemma.isEmpty) return [];
    final args = <Variable>[
      Variable.withString(_cache),
      Variable.withString(lemma),
      Variable.withString(account.cloudUid),
    ];
    final placeholders = List.filled(platformGrants.length, '(?,?)').join(',');
    final grantSql = platformGrants.isEmpty
        ? '0'
        : "(scope='platform' AND (material_id,release_id) IN (VALUES $placeholders))";
    for (final ref in platformGrants) {
      args.addAll(_vars([ref.materialId, ref.releaseId]));
    }
    var cursorSql = '';
    if (after != null) {
      if (after.lemma != lemma) throw ArgumentError('Cursor word mismatch');
      _key(after.content);
      cursorSql = 'AND (scope,owner_key,material_id,release_id,transcript_sha256,segment_id) > (?,?,?,?,?,?)';
      args.addAll(
        _vars([
          after.content.scope.name,
          after.content.ownerId ?? '',
          after.content.materialId,
          after.content.releaseId,
          after.transcriptSha256,
          after.segmentId,
        ]),
      );
    }
    args.add(Variable.withInt(limit));
    final rows = await db.customSelect("""
      SELECT * FROM content_cache_occurrences
      WHERE cache_key=? AND lemma=? AND ((scope='private' AND owner_key=?) OR ($grantSql))
      $cursorSql
      ORDER BY scope,owner_key,material_id,release_id,transcript_sha256,segment_id LIMIT ?
    """, variables: args).get();
    return rows.map(_decode).toList(growable: false);
  }

  WordOccurrence _decode(QueryRow row) {
    final material = row.read<String>('material_id'),
        release = row.read<String>('release_id');
    final ref = row.read<String>('scope') == 'platform'
        ? ContentRef.platform(materialId: material, releaseId: release)
        : ContentRef.private(
            ownerId: row.read<String>('owner_key'),
            materialId: material,
            releaseId: release,
          );
    return WordOccurrence(
      lemma: row.read<String>('lemma'),
      content: ref,
      transcriptSha256: row.read<String>('transcript_sha256'),
      segmentId: row.read<String>('segment_id'),
      startMs: row.read<int>('start_ms'),
      endMs: row.read<int>('end_ms'),
    );
  }
}

import 'package:drift/drift.dart';

/// Additive local cache schema. Existing material and vocabulary tables remain
/// authoritative until a separately accepted cutover.
Future<void> createContentCacheSchema(GeneratedDatabase db) async {
  await db.customStatement("""
    CREATE TABLE IF NOT EXISTS content_cache_releases (
      cache_key TEXT NOT NULL, scope TEXT NOT NULL, owner_key TEXT NOT NULL,
      material_id TEXT NOT NULL, release_id TEXT NOT NULL,
      manifest_sha256 TEXT NOT NULL CHECK(length(manifest_sha256)=64),
      manifest_json TEXT NOT NULL,
      PRIMARY KEY(cache_key,scope,owner_key,material_id,release_id),
      CHECK((scope='platform' AND owner_key='') OR
            (scope='private' AND length(owner_key)>0))
    )
  """);
  await db.customStatement("""
    CREATE TABLE IF NOT EXISTS content_cache_heads (
      cache_key TEXT NOT NULL, scope TEXT NOT NULL, owner_key TEXT NOT NULL,
      material_id TEXT NOT NULL, generation INTEGER NOT NULL CHECK(generation>0),
      release_id TEXT,
      PRIMARY KEY(cache_key,scope,owner_key,material_id),
      CHECK((scope='platform' AND owner_key='') OR
            (scope='private' AND length(owner_key)>0)),
      FOREIGN KEY(cache_key,scope,owner_key,material_id,release_id)
        REFERENCES content_cache_releases(cache_key,scope,owner_key,material_id,release_id)
    )
  """);
  await db.customStatement("""
    CREATE TABLE IF NOT EXISTS content_cache_occurrences (
      cache_key TEXT NOT NULL, scope TEXT NOT NULL, owner_key TEXT NOT NULL,
      material_id TEXT NOT NULL, release_id TEXT NOT NULL,
      transcript_sha256 TEXT NOT NULL CHECK(length(transcript_sha256)=64),
      lemma TEXT NOT NULL, segment_id TEXT NOT NULL,
      start_ms INTEGER NOT NULL CHECK(start_ms>=0),
      end_ms INTEGER NOT NULL CHECK(end_ms>start_ms),
      PRIMARY KEY(cache_key,scope,owner_key,material_id,release_id,transcript_sha256,lemma,segment_id),
      FOREIGN KEY(cache_key,scope,owner_key,material_id,release_id)
        REFERENCES content_cache_releases(cache_key,scope,owner_key,material_id,release_id)
    )
  """);
  await db.customStatement("""
    CREATE INDEX IF NOT EXISTS content_cache_occurrence_lookup
    ON content_cache_occurrences(cache_key,lemma,scope,owner_key,material_id,release_id,transcript_sha256,segment_id)
  """);
}

'use strict';

const assert = require('node:assert/strict');
const { gzipSync } = require('node:zlib');
const { performance } = require('node:perf_hooks');
const { test } = require('node:test');
const {
  SNAPSHOT_SAFE_BYTES,
  MAX_FIRESTORE_DOCUMENT_BYTES,
  firestoreDocumentSizeBytes,
  validateAccountCatalogSnapshot,
} = require('../../firebase-functions/src/sync_v3/schemas/account-snapshot.cjs');

const OWNER = 'synthetic-owner';
const SNAPSHOT_PATH = ['users', OWNER, 'snapshots', 'catalog'];
const DIGEST = 'a'.repeat(64);

function fixture(count) {
  const folders = Array.from({ length: Math.max(8, Math.ceil(count / 20)) },
    (_, index) => ({
      id: `folder-${index}`,
      name: index % 5 === 0 ? `科技新聞 資料夾 Technology Briefing ${index}` : `English Studies ${index}`,
      parentId: index % 4 === 0 && index >= 4 ? `folder-${index - 4}` : null,
      libraryFields: {
        folderName: { revision: index + 1, opId: `operation-${index}` },
      },
    }));
  const materials = Array.from({ length: count }, (_, index) => {
    const title = index % 3 === 0
      ? `科技新聞 English Listening Material ${index}`
      : `Advanced Listening Material ${index}`;
    const longName = index % 40 === 0 ? `${'Long-Mixed-Name-教材-'.repeat(12)}${index}.m4a` : null;
    return {
      id: `material-${index}`,
      displayName: title,
      // Legacy rows remain unknown. Never infer the original filename from title.
      sourceFileName: index % 5 === 0 ? null : (longName ?? `${title}.m4a`),
      assetId: `asset-${index}`,
      sha256: DIGEST,
      byteLength: 8_000_000 + index,
      mediaType: 'audio/mp4',
      revision: index + 1,
      folderIds: [`folder-${index % folders.length}`],
      libraryFields: {
        materialTitle: { revision: index + 1, opId: `title-${index}` },
        materialFolders: { revision: index + 1, opId: `folders-${index}` },
      },
      subtitleTracks: [
        { languageTag: 'en', sha256: DIGEST, byteLength: 16_384, revision: 1, offsetMs: 0, cueProjection: 'original' },
        { languageTag: 'zh-TW', sha256: DIGEST, byteLength: 19_456, revision: 1, offsetMs: 0, cueProjection: 'original' },
      ],
      learningManifest: {
        documentId: DIGEST, sha256: DIGEST, byteLength: 48_000, revision: 1,
      },
    };
  });
  const tombstones = Array.from({ length: Math.floor(count / 10) }, (_, index) => ({
    scope: index % 2 === 0 ? 'materials' : 'folders',
    id: `deleted-${index}`,
    revision: count + index + 1,
  }));
  const standaloneSubtitles = Array.from({ length: Math.floor(count / 8) }, (_, index) => ({
    id: `standalone-${index}`,
    bindingId: `binding-${index}`,
    relativePath: `English Studies/Unit ${index}/episode-${index}.srt`,
    sha256: DIGEST,
    byteLength: 24_000,
    revision: index + 1,
  }));
  return {
    schemaVersion: 1,
    epoch: 1,
    revision: count * 10,
    highWater: count * 10,
    folders,
    materials,
    standaloneSubtitles,
    tombstones,
  };
}

function measure(count) {
  const payload = fixture(count);
  const jsonStart = performance.now();
  const json = JSON.stringify(payload);
  const serializeMs = performance.now() - jsonStart;
  const jsonBytes = Buffer.byteLength(json, 'utf8');
  const compressionStart = performance.now();
  const gzipBytes = gzipSync(json).byteLength;
  const gzipMs = performance.now() - compressionStart;
  const parseStart = performance.now();
  const parsed = JSON.parse(json);
  const parseMs = performance.now() - parseStart;
  const documentBytes = firestoreDocumentSizeBytes(SNAPSHOT_PATH, parsed);
  return {
    count,
    jsonBytes,
    firestoreDocumentBytes: documentBytes,
    gzipBytes,
    serializeMs: Number(serializeMs.toFixed(3)),
    deserializeMs: Number(parseMs.toFixed(3)),
    gzipMs: Number(gzipMs.toFixed(3)),
    safe: documentBytes <= SNAPSHOT_SAFE_BYTES,
  };
}

test('Account Catalog Snapshot size benchmark (synthetic fixtures)', (t) => {
  const sizes = [291, 500, 1_000, 2_000, 5_000];
  const rows = sizes.map(measure);
  for (const row of rows) {
    t.diagnostic(JSON.stringify(row));
  }
  assert.ok(rows[0].firestoreDocumentBytes < SNAPSHOT_SAFE_BYTES,
    'the 291-material fixture should remain under the 700 KiB engineering threshold');
  assert.equal(rows.every((row) => row.firestoreDocumentBytes < MAX_FIRESTORE_DOCUMENT_BYTES), false,
    'large-account cases must exercise the Firestore hard-limit path');
  assert.throws(() => validateAccountCatalogSnapshot({
    ...fixture(1), highWater: 0,
  }), /snapshot envelope/);
  const contentLeak = fixture(1);
  contentLeak.materials[0].subtitleTracks[0].body = 'subtitle body must not enter the catalog';
  assert.throws(() => validateAccountCatalogSnapshot(contentLeak), /Unexpected field/);
});

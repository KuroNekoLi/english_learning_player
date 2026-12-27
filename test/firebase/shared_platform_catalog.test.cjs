'use strict';
const assert = require('node:assert/strict');
const { createHash } = require('node:crypto');
const { test } = require('node:test');

const { PLATFORM_OWNER, domainPaths, runDomainProjection } = require('../../firebase-functions/src/sync_v3/domain.cjs');
const { ensureUserSyncV3Bootstrap } = require('../../firebase-functions/src/sync_v3/user-bootstrap.cjs');
const { createV3CatalogProjector, sourceTarget } = require('../../firebase-functions/src/sync_v3/catalog.cjs');
const { splitCatalogSnapshot, partitionPath } = require('../../firebase-functions/src/sync_v3/catalog-partitions.cjs');
const { createMediaPlaybackHandler, verifiedMediaPath, verifiedPlatformMediaPath } = require('../../firebase-functions/src/media/media-playback.cjs');
const { createMaterialTextReader } = require('../../firebase-functions/src/media/material-text-reader.cjs');

const FieldValue = {
  serverTimestamp: () => '__TS__',
  delete: () => '__DEL__',
};

function memoryDb(initial = {}) {
  const rows = new Map(Object.entries(initial));
  const ref = (path) => ({
    path,
    get: async () => snapshot(path),
    doc: (id) => ref(`${path}/${id}`),
    collection: (name) => query(`${path}/${name}`),
  });
  function query(path) {
    const filters = [];
    const q = {
      query: true,
      path,
      doc: (id) => ref(`${path}/${id}`),
      where(field, op, value) {
        filters.push({ field, op, value });
        return q;
      },
      limit() { return q; },
      get: async () => {
        const docs = [...rows.keys()]
          .filter((k) => k.startsWith(path + '/') && !k.slice(path.length + 1).includes('/'))
          .map(snapshot)
          .filter((d) => filters.every((f) => f.op === '==' && d.data()[f.field] === f.value));
        return { docs, size: docs.length, empty: docs.length === 0 };
      },
    };
    return q;
  }
  const snapshot = (path) => ({
    id: path.split('/').at(-1),
    ref: { path },
    exists: rows.has(path),
    data: () => structuredClone(rows.get(path)),
  });
  return {
    rows,
    doc: ref,
    collection: ref,
    runTransaction: async (fn) => {
      const pending = new Map();
      const tx = {
        get: async (r) => snapshot(r.path),
        getAll: async (...refs) => refs.map((r) => snapshot(r.path)),
        set: (r, d) => pending.set(r.path, structuredClone(d)),
        create: (r, d) => {
          assert.equal(rows.has(r.path) || pending.has(r.path), false, `already exists: ${r.path}`);
          pending.set(r.path, structuredClone(d));
        },
        update: (r, d) => {
          assert.equal(rows.has(r.path), true, `missing update target: ${r.path}`);
          pending.set(r.path, { ...structuredClone(rows.get(r.path)), ...structuredClone(d) });
        },
        delete: (r) => pending.set(r.path, null),
      };
      const out = await fn(tx);
      for (const [k, v] of pending) {
        if (v === null) rows.delete(k);
        else rows.set(k, v);
      }
      return out;
    },
  };
}

test('ensureUserSyncV3Bootstrap is idempotent and initializes empty catalog/progress/wordBank baselines', async () => {
  const db = memoryDb();
  const uid = 'newUser123';
  const first = await ensureUserSyncV3Bootstrap({ db, FieldValue, uid });
  assert.equal(first.status, 'bootstrapped');
  assert.equal(db.rows.get(`users/${uid}/syncV3/manifest`).status, 'ACTIVE');
  assert.equal(db.rows.get(`users/${uid}/syncV3/catalogState`).partitionCount, 1);
  assert.equal(db.rows.get(`users/${uid}/syncV3/catalogState`).ready, true);
  assert.equal(db.rows.get(`users/${uid}/syncV3/progressState`).ready, true);
  const wbState = db.rows.get(`users/${uid}/syncV3/wordBankState`);
  assert.equal(wbState.ready, true);
  assert.equal(wbState.baselineRevision, 0);
  assert.equal(db.rows.get(`users/${uid}/syncV3/wordBankState/baselines/${wbState.baselineId}`).entryCount, 0);

  const second = await ensureUserSyncV3Bootstrap({ db, FieldValue, uid });
  assert.equal(second.status, 'already_ready');
});

test('runDomainProjection auto-bootstraps missing user state and supports PLATFORM_OWNER catalog', async () => {
  const db = memoryDb();
  const uid = 'autoBootUser';
  db.rows.set(`users/${uid}/progress/m1`, {
    revision: 1,
    checkpoint: { ownerId: uid, materialId: 'm1', positionMs: 42 },
  });
  await runDomainProjection({
    db,
    FieldValue,
    uid,
    domain: 'progress',
    eventId: 'ev-1',
    operation: 'project_progress',
    logger: { info() {} },
    prepare: async () => ({
      events: [{ entityScope: 'progress', entityId: 'm1', operation: 'upsert', payload: { materialId: 'm1' } }],
    }),
  });
  assert.equal(db.rows.get(`users/${uid}/syncV3/progressState`).revision, 1);

  const pPaths = domainPaths(PLATFORM_OWNER, 'catalog');
  assert.equal(pPaths.state, 'platformCatalog/v1/syncV3/catalogState');
  db.rows.set(pPaths.state, {
    protocolVersion: 3,
    domain: 'catalog',
    generation: 1,
    revision: 0,
    retentionFloor: 0,
    snapshotGeneration: 1,
    ready: true,
    partitionCount: 4,
  });
  const empty = { schemaVersion: 1, epoch: 1, revision: 0, highWater: 0, materials: [], folders: [], standaloneSubtitles: [], tombstones: [] };
  for (const part of splitCatalogSnapshot({ uid: PLATFORM_OWNER, snapshot: empty, generation: 1, count: 4 }).parts) {
    db.rows.set(partitionPath(PLATFORM_OWNER, 1, part.index, 4), part);
  }
  const sha = 'a'.repeat(64);
  db.rows.set('platformCatalog/v1/materials/bbc_123', {
    schemaVersion: 1,
    ownerId: PLATFORM_OWNER,
    materialId: 'bbc_123',
    title: 'Shared BBC',
    audioAssetId: 'asset_123',
    assetSha256: sha,
    byteLength: 1234,
    mediaType: 'audio/mp4',
    storagePath: `platform/assets/asset_123/${sha}`,
    status: 'cloudReady',
  });
  const project = createV3CatalogProjector({ db, FieldValue, logger: { info() {} } });
  const res = await project({
    uid: PLATFORM_OWNER,
    eventId: 'plat-ev-1',
    targets: [sourceTarget('materials/bbc_123')],
  });
  assert.equal(res.sequence, 1);
  assert.equal(db.rows.get('platformCatalog/v1/syncV3/catalogState').revision, 1);
});

test('media playback and material text reader serve platform to any user while isolating private materials', async () => {
  const sha = 'b'.repeat(64);
  const subBytes = Buffer.from('1\n00:00:00,000 --> 00:00:01,000\nHello\n', 'utf8');
  const subSha = createHash('sha256').update(subBytes).digest('hex');
  const learnBytes = Buffer.from('{"v":1}', 'utf8');
  const learnSha = createHash('sha256').update(learnBytes).digest('hex');

  const legacyPlatformStorage = `users/ownerA/assets/asset_plat/${sha}`;
  const legacySubStorage = `users/ownerA/subtitles/bbc_shared/${subSha}`;
  const newLearnStorage = `platform/learning/bbc_shared/${learnSha}`;
  const privStorage = `users/ownerA/assets/asset_priv/${sha}`;
  const privSubStorage = `users/ownerA/subtitles/priv_1/${subSha}`;

  const db = memoryDb({
    'platformCatalog/v1/materials/bbc_shared': {
      schemaVersion: 1, ownerId: 'platform', materialId: 'bbc_shared', title: 'Shared',
      audioAssetId: 'asset_plat', assetSha256: sha, byteLength: 50, mediaType: 'audio/mp4',
      storagePath: legacyPlatformStorage, status: 'cloudReady',
    },
    'platformCatalog/v1/mediaAssets/asset_plat': {
      schemaVersion: 1, ownerId: 'platform', assetId: 'asset_plat', sha256: sha,
      byteLength: 50, mediaType: 'audio/mp4', storagePath: legacyPlatformStorage,
    },
    'platformCatalog/v1/materials/bbc_shared/subtitleTracks/en': {
      schemaVersion: 1, ownerId: 'platform', materialId: 'bbc_shared', languageTag: 'en',
      sha256: subSha, byteLength: subBytes.length, revision: 1, offsetMs: 0,
      storagePath: legacySubStorage, cueProjection: 'bilingual',
    },
    'platformCatalog/v1/materials/bbc_shared/learningDocuments/current': {
      schemaVersion: 1, ownerId: 'platform', materialId: 'bbc_shared', documentId: learnSha,
      sha256: learnSha, byteLength: learnBytes.length, storagePath: newLearnStorage,
    },
    'users/ownerA/materials/priv_1': {
      schemaVersion: 1, ownerId: 'ownerA', materialId: 'priv_1', title: 'Private',
      audioAssetId: 'asset_priv', assetSha256: sha, byteLength: 50, mediaType: 'audio/mp4',
      storagePath: privStorage, status: 'cloudReady',
    },
    'users/ownerA/mediaAssets/asset_priv': {
      schemaVersion: 1, ownerId: 'ownerA', assetId: 'asset_priv', sha256: sha,
      byteLength: 50, mediaType: 'audio/mp4', storagePath: privStorage,
    },
    'users/ownerA/materials/priv_1/subtitleTracks/en': {
      schemaVersion: 1, ownerId: 'ownerA', materialId: 'priv_1', languageTag: 'en',
      sha256: subSha, byteLength: subBytes.length, revision: 1, offsetMs: 0,
      storagePath: privSubStorage, cueProjection: 'original',
    },
  });

  const signed = [];
  const playback = createMediaPlaybackHandler({
    verifyMaterial: (...args) => verifiedMediaPath(db, ...args),
    verifyPlatformMaterial: (...args) => verifiedPlatformMediaPath(db, ...args),
    signRead: async (p) => { signed.push(p); return `https://signed.test/${p}`; },
  });

  const blobs = new Map([
    [legacySubStorage, subBytes],
    [newLearnStorage, learnBytes],
    [privSubStorage, subBytes],
  ]);
  const textReader = createMaterialTextReader({
    db,
    bucket: {
      file: (p) => ({
        download: async () => {
          if (!blobs.has(p)) throw Object.assign(new Error('missing'), { code: 404 });
          return [blobs.get(p)];
        },
      }),
    },
  });

  const authB = { uid: 'userB', token: {} };
  const authA = { uid: 'ownerA', token: {} };

  const pRes = await playback({ auth: authB, data: { materialId: 'bbc_shared', sha256: sha, scope: 'platform' } });
  assert.equal(pRes.url, `https://signed.test/${legacyPlatformStorage}`);

  await assert.rejects(
    playback({ auth: authB, data: { materialId: 'priv_1', sha256: sha, scope: 'private' } }),
    { code: 'not-found' },
  );
  await assert.rejects(
    playback({ auth: authB, data: { materialId: 'priv_1', sha256: sha } }),
    { code: 'not-found' },
  );
  const aPriv = await playback({ auth: authA, data: { materialId: 'priv_1', sha256: sha, scope: 'private' } });
  assert.equal(aPriv.url, `https://signed.test/${privStorage}`);

  const subB = await textReader({ auth: authB, data: { kind: 'subtitle', materialId: 'bbc_shared', sha256: subSha, scope: 'platform' } });
  assert.equal(Buffer.from(subB.bytesBase64, 'base64').equals(subBytes), true);
  const learnB = await textReader({ auth: authB, data: { kind: 'learning', materialId: 'bbc_shared', sha256: learnSha, scope: 'platform' } });
  assert.equal(learnB.text, '{"v":1}');

  await assert.rejects(
    textReader({ auth: authB, data: { kind: 'subtitle', materialId: 'priv_1', sha256: subSha, scope: 'private' } }),
    { code: 'not-found' },
  );
  assert.deepEqual(signed, [legacyPlatformStorage, privStorage]);
});

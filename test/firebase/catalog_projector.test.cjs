'use strict';

const assert = require('node:assert/strict');
const { test } = require('node:test');
const { createCatalogProjector, applyCatalogMutation } = require('../../firebase-functions/catalog-projector.cjs');

const serverTimestamp = Symbol('serverTimestamp');
const FieldValue = { serverTimestamp: () => serverTimestamp };

function baseSnapshot() {
  return {
    schemaVersion: 1,
    epoch: 2,
    revision: 0,
    highWater: 0,
    folders: [],
    materials: [],
    standaloneSubtitles: [],
    tombstones: [],
  };
}

function material(id, extra = {}) {
  return {
    materialId: id,
    title: `Lesson ${id}`,
    sourceFileName: null,
    audioAssetId: `asset-${id}`,
    assetSha256: 'a'.repeat(64),
    byteLength: 2048,
    mediaType: 'audio/mp4',
    status: 'cloudReady',
    ...extra,
  };
}

function harness(snapshot = baseSnapshot()) {
  let transactionOptions;
  const documents = new Map([
    ['users/owner/snapshots/catalog', snapshot],
    ['users/owner/syncV2/state', { epoch: snapshot.epoch, catalogRevision: snapshot.highWater, catalogReady: true }],
  ]);
  const db = {
    doc: (path) => ({ path }),
    async runTransaction(callback, options) {
      transactionOptions = options;
      const pending = [];
      const tx = {
        async get(ref) {
          const data = documents.get(ref.path);
          return { exists: data !== undefined, data: () => data };
        },
        set(ref, value) { pending.push([ref.path, value]); },
        create(ref, value) {
          if (documents.has(ref.path)) throw new Error('already exists');
          pending.push([ref.path, value]);
        },
      };
      const value = await callback(tx);
      for (const [path, data] of pending) documents.set(path, data);
      return value;
    },
  };
  return { db, documents, getTransactionOptions: () => transactionOptions };
}

test('catalog projector allows additional retries for hot account snapshots', async () => {
  const { db, getTransactionOptions } = harness();
  const project = createCatalogProjector({ db, FieldValue });
  await project(
    { id: 'catalog-contention-event', params: { uid: 'owner' } },
    { scope: 'materials', id: 'lesson-1', operation: 'upsert', entity: material('lesson-1') },
  );
  assert.equal(getTransactionOptions().maxAttempts, 20);
});

test('material and LibraryChange projections preserve field-level versions and tombstones', () => {
  let snapshot = applyCatalogMutation(baseSnapshot(), {
    scope: 'materials', id: 'lesson-1', operation: 'upsert', entity: material('lesson-1'),
  }, 1);
  snapshot = applyCatalogMutation(snapshot, {
    scope: 'library', id: 'lesson-1', operation: 'upsert',
    entity: { field: 'materialTitle', entityId: 'lesson-1', value: 'Edited title', revision: 3, opId: 'op-3' },
  }, 2);
  snapshot = applyCatalogMutation(snapshot, {
    scope: 'library', id: 'lesson-1', operation: 'upsert',
    entity: { field: 'materialTitle', entityId: 'lesson-1', value: 'Stale title', revision: 2, opId: 'op-2' },
  }, 3);
  assert.equal(snapshot.materials[0].displayName, 'Edited title');
  assert.equal(snapshot.highWater, 3);

  snapshot = applyCatalogMutation(snapshot, {
    scope: 'library', id: 'lesson-1', operation: 'upsert',
    entity: { field: 'materialDeleted', entityId: 'lesson-1', value: '1', revision: 4, opId: 'op-4' },
  }, 4);
  assert.equal(snapshot.materials.length, 0);
  assert.deepEqual(snapshot.tombstones, [{ scope: 'materials', id: 'lesson-1', revision: 4 }]);
});

test('subtitle and standalone subtitle mutations project manifests without body fields', () => {
  let snapshot = applyCatalogMutation(baseSnapshot(), {
    scope: 'materials', id: 'lesson-1', operation: 'upsert', entity: material('lesson-1'),
  }, 1);
  snapshot = applyCatalogMutation(snapshot, {
    scope: 'subtitles', id: 'lesson-1:en', operation: 'upsert',
    entity: { materialId: 'lesson-1', languageTag: 'en', sha256: 'b'.repeat(64), byteLength: 400, revision: 2, offsetMs: 0 },
  }, 2);
  assert.equal(snapshot.materials[0].subtitleTracks.length, 1);
  assert.equal('body' in snapshot.materials[0].subtitleTracks[0], false);
  snapshot = applyCatalogMutation(snapshot, {
    scope: 'standaloneSubtitles', id: 'srt-1', operation: 'upsert',
    entity: { fileId: 'srt-1', bindingId: 'binding-1', relativePath: 'Unit/lesson.srt', sha256: 'c'.repeat(64), byteLength: 300, revision: 1, createdAtMs: 1, updatedAtMs: 1 },
  }, 3);
  assert.equal(snapshot.standaloneSubtitles[0].relativePath, 'Unit/lesson.srt');
});

test('transaction projector updates snapshot, state and direct-payload journal atomically and de-duplicates retries', async () => {
  const { db, documents } = harness();
  const project = createCatalogProjector({ db, FieldValue });
  const event = { id: 'cloud-event-1', params: { uid: 'owner' } };
  const mutation = { scope: 'materials', id: 'lesson-1', operation: 'upsert', entity: material('lesson-1') };

  assert.equal(await project(event, mutation), 1);
  assert.equal(await project(event, mutation), 1);
  const snapshot = documents.get('users/owner/snapshots/catalog');
  const state = documents.get('users/owner/syncV2/state');
  const journal = [...documents.entries()].find(([path]) => path.includes('/catalogEvents/items/'))[1];
  assert.equal(snapshot.highWater, 1);
  assert.equal(state.catalogRevision, 1);
  assert.equal(journal.protocolVersion, 2);
  assert.deepEqual(journal.payload, mutation);
  assert.equal([...documents.keys()].filter((path) => path.includes('/catalogEvents/items/')).length, 1);
});

test('delayed source trigger projects the current Firestore document image', async () => {
  const { db, documents } = harness();
  documents.set('users/owner/materials/lesson-1', material('lesson-1', {
    title: 'Latest source title',
    assetSha256: 'd'.repeat(64),
  }));
  const project = createCatalogProjector({ db, FieldValue });
  await project(
    { id: 'delayed-trigger', params: { uid: 'owner' } },
    { scope: 'materials', id: 'lesson-1', operation: 'delete', entity: material('lesson-1') },
    db.doc('users/owner/materials/lesson-1'),
  );
  const snapshot = documents.get('users/owner/snapshots/catalog');
  const journal = [...documents.entries()].find(([path]) => path.includes('/catalogEvents/items/'))[1];
  assert.equal(snapshot.materials[0].displayName, 'Latest source title');
  assert.equal(snapshot.materials[0].sha256, 'd'.repeat(64));
  assert.equal(journal.operation, 'upsert');
});

test('projector waits for a ready backfill and rejects catalog hard-limit overflow', async () => {
  const notReady = harness();
  notReady.documents.set('users/owner/syncV2/state', { epoch: 2, catalogRevision: 0, catalogReady: false });
  const project = createCatalogProjector({ db: notReady.db, FieldValue });
  await assert.rejects(
    project({ id: 'event', params: { uid: 'owner' } }, { scope: 'materials', id: 'm', operation: 'upsert', entity: material('m') }),
    (error) => error.code === 'catalog_snapshot_not_ready',
  );

  const tooLarge = baseSnapshot();
  tooLarge.folders.push(...Array.from({ length: 5000 }, (_, index) => ({
    id: `folder-${index}`,
    name: '長資料夾名稱'.repeat(20),
    parentId: null,
  })));
  const large = harness(tooLarge);
  const largeProject = createCatalogProjector({ db: large.db, FieldValue });
  await assert.rejects(
    largeProject({ id: 'event-large', params: { uid: 'owner' } }, { scope: 'materials', id: 'm', operation: 'upsert', entity: material('m') }),
    (error) => error.code === 'snapshot_document_too_large',
  );
  assert.equal(large.documents.get('users/owner/syncV2/state').catalogRevision, 0);
});

test('publication metadata persists in snapshot across metadata-less updates', () => {
  const fields = {publishedAt:'2026-12-06T12:00:00Z',publishedAtPrecision:'estimated',sourceChannelId:'bbc',sourceChannelName:'BBC News'};
  let snapshot = applyCatalogMutation(baseSnapshot(), {scope:'materials',id:'lesson',operation:'upsert',entity:material('lesson',fields)},1);
  snapshot = applyCatalogMutation(snapshot,{scope:'materials',id:'lesson',operation:'upsert',entity:material('lesson')},2);
  for (const [key,value] of Object.entries(fields)) assert.equal(snapshot.materials[0][key],value);
});

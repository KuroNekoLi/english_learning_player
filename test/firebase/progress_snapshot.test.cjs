'use strict';

const assert = require('node:assert/strict');
const { test } = require('node:test');
const {
  applyProgressSnapshot,
  createProgressSnapshotProjector,
} = require('../../firebase-functions/src/sync_v3/schemas/progress-snapshot.cjs');

const FieldValue = { serverTimestamp: () => 'server-time' };
const empty = () => ({ schemaVersion: 1, epoch: 1, revision: 0, highWater: 0, entries: [] });

function harness({ ready = true, snapshot = empty(), source = undefined } = {}) {
  const documents = new Map([
    ['users/owner/snapshots/progress', snapshot],
    ['users/owner/syncV2/state', { epoch: 1, progressRevision: snapshot.highWater, progressReady: ready }],
  ]);
  if (source !== undefined) documents.set('users/owner/progress/lesson-1', source);
  const db = {
    doc: (path) => ({ path }),
    async runTransaction(callback) {
      const writes = [];
      const tx = {
        async get(ref) {
          const record = documents.get(ref.path);
          return { exists: record !== undefined, data: () => record };
        },
        set(ref, value) { writes.push([ref.path, value]); },
        create(ref, value) { writes.push([ref.path, value]); },
      };
      const value = await callback(tx);
      for (const [path, record] of writes) documents.set(path, record);
      return value;
    },
  };
  return { db, documents };
}

function event(id, materialId, canonical) {
  return {
    id,
    params: { uid: 'owner', materialId },
    data: {
      before: { exists: canonical != null, data: () => canonical },
      after: { exists: canonical != null, data: () => canonical },
    },
  };
}

test('sparse snapshot stores only existing canonical progress and removes deletions', () => {
  let snapshot = empty();
  const checkpoint = { materialId: 'lesson-1', positionMs: 42000, state: 'paused' };
  snapshot = applyProgressSnapshot(snapshot, 'lesson-1', 'upsert', { revision: 2, checkpoint });
  assert.equal(snapshot.entries.length, 1);
  assert.equal(snapshot.entries[0].checkpoint.positionMs, 42000);
  snapshot = applyProgressSnapshot(snapshot, 'lesson-1', 'delete', null);
  assert.deepEqual(snapshot.entries, []);
});

test('pure snapshot reducer ignores a lower canonical revision', () => {
  const snapshot = {
    ...empty(),
    entries: [{
      materialId: 'lesson-1', revision: 12,
      checkpoint: { materialId: 'lesson-1', positionMs: 600000, state: 'paused' },
    }],
  };
  const stale = applyProgressSnapshot(snapshot, 'lesson-1', 'upsert', {
    revision: 11,
    checkpoint: { materialId: 'lesson-1', positionMs: 480000, state: 'paused' },
  });
  assert.equal(stale, snapshot);
});

test('progress trigger atomically updates sparse snapshot, separate scope revision and v2 payload', async () => {
  const canonical = {
    revision: 4,
    checkpoint: { materialId: 'lesson-1', positionMs: 42000, state: 'paused' },
  };
  const { db, documents } = harness({ source: canonical });
  const project = createProgressSnapshotProjector({ db, FieldValue });
  const first = event('progress-event-1', 'lesson-1', canonical);

  assert.equal(await project(first), 1);
  assert.equal(await project(first), 1);
  const snapshot = documents.get('users/owner/snapshots/progress');
  const state = documents.get('users/owner/syncV2/state');
  const journal = [...documents.entries()].find(([path]) => path.includes('/progressEvents/items/'))[1];
  assert.equal(snapshot.entries.length, 1);
  assert.equal(snapshot.highWater, 1);
  assert.equal(state.progressRevision, 1);
  assert.equal(state.catalogRevision, undefined);
  assert.equal(journal.payload.checkpoint.positionMs, 42000);
  assert.equal([...documents.keys()].filter((path) => path.includes('/progressEvents/items/')).length, 1);
});

test('older trigger projects current authoritative state and does not advance revision twice', async () => {
  const latest = { revision: 12, checkpoint: { materialId: 'lesson-1', positionMs: 600000, state: 'paused' } };
  const { db, documents } = harness({ source: latest });
  const project = createProgressSnapshotProjector({ db, FieldValue });
  await project(event('new-event', 'lesson-1', latest));
  const writesBefore = [...documents.keys()].filter((path) => path.includes('/progressEvents/items/')).length;
  await project(event('delayed-old-event', 'lesson-1', {
    revision: 11,
    checkpoint: { materialId: 'lesson-1', positionMs: 480000, state: 'paused' },
  }));
  const snapshot = documents.get('users/owner/snapshots/progress');
  const state = documents.get('users/owner/syncV2/state');
  assert.equal(snapshot.entries[0].revision, 12);
  assert.equal(snapshot.entries[0].checkpoint.positionMs, 600000);
  assert.equal(state.progressRevision, 1);
  assert.equal([...documents.keys()].filter((path) => path.includes('/progressEvents/items/')).length, writesBefore);
});

test('delayed delete cannot erase a recreated canonical progress document', async () => {
  const recreated = {
    revision: 1,
    checkpoint: { materialId: 'lesson-1', positionMs: 12000, state: 'paused' },
  };
  const snapshot = {
    ...empty(), revision: 5, highWater: 5,
    entries: [{
      materialId: 'lesson-1', revision: 12,
      checkpoint: { materialId: 'lesson-1', positionMs: 600000, state: 'paused' },
    }],
  };
  const { db, documents } = harness({ snapshot, source: recreated });
  const project = createProgressSnapshotProjector({ db, FieldValue });
  await project(event('delayed-delete', 'lesson-1', null));
  const result = documents.get('users/owner/snapshots/progress');
  assert.equal(result.entries.length, 1);
  assert.equal(result.entries[0].revision, 1);
  assert.equal(result.entries[0].checkpoint.positionMs, 12000);
  assert.equal(result.highWater, 6);
});

test('progress trigger does not publish before sparse backfill is ready', async () => {
  const { db } = harness({ ready: false });
  const project = createProgressSnapshotProjector({ db, FieldValue });
  await assert.rejects(
    project(event('event', 'lesson-1', {
      revision: 1,
      checkpoint: { materialId: 'lesson-1', positionMs: 1, state: 'paused' },
    })),
    (error) => error.code === 'progress_snapshot_not_ready',
  );
});

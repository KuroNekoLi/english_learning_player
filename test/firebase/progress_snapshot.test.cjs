'use strict';

const assert = require('node:assert/strict');
const { test } = require('node:test');
const {
  applyProgressSnapshot,
  createProgressSnapshotProjector,
} = require('../../firebase-functions/progress-snapshot.cjs');

const FieldValue = { serverTimestamp: () => 'server-time' };
const empty = () => ({ schemaVersion: 1, epoch: 1, revision: 0, highWater: 0, entries: [] });

function harness({ ready = true, snapshot = empty() } = {}) {
  const documents = new Map([
    ['users/owner/snapshots/progress', snapshot],
    ['users/owner/syncV2/state', { epoch: 1, progressRevision: snapshot.highWater, progressReady: ready }],
  ]);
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

test('progress trigger atomically updates sparse snapshot, separate scope revision and v2 payload', async () => {
  const { db, documents } = harness();
  const project = createProgressSnapshotProjector({ db, FieldValue });
  const canonical = {
    revision: 4,
    checkpoint: { materialId: 'lesson-1', positionMs: 42000, state: 'paused' },
  };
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

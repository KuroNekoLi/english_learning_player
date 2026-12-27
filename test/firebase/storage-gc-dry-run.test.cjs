'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { buildStorageGcDryRun } = require('../../firebase-functions/src/explorer/storage-gc-dry-run.cjs');

function snapshot(entries) {
  return { docs: entries.map(([path, storagePath]) => ({
    id: path.split('/').pop(),
    ref: { path },
    get: (key) => key === 'storagePath' ? storagePath : undefined,
  })) };
}

function fakeDb(collections, groups) {
  return {
    collection: (path) => ({ get: async () => snapshot(collections[path] || []) }),
    collectionGroup: (name) => ({
      where: () => ({ get: async () => snapshot(groups[name] || []) }),
    }),
  };
}

function fakeFile(name, updated, generation = '10', size = 25) {
  return {
    name,
    getMetadata: async () => [{
      updated,
      generation,
      size: String(size),
      metadata: { sha256: 'a'.repeat(64) },
    }],
  };
}

test('dry-run reports only aged, unreferenced subtitle and learning objects', async () => {
  const uid = 'owner-1';
  const db = fakeDb({
    ['users/' + uid + '/materials']: [['m1', 'users/owner-1/assets/a/hash']],
    ['users/' + uid + '/mediaAssets']: [['a', 'users/owner-1/assets/a/hash']],
    ['users/' + uid + '/standaloneSubtitleFiles']: [['s1', 'users/owner-1/subtitles/standalone-s1/hash']],
    ['users/' + uid + '/learningDocuments']: [],
  }, {
    subtitleTracks: [['users/owner-1/materials/m1/subtitleTracks/en', 'users/owner-1/subtitles/m1/hash']],
    learningDocuments: [['users/owner-1/materials/m2/learningDocuments/current', 'users/owner-1/learning/m2/current']],
  });
  const old = '2026-01-01T00:00:00.000Z';
  const recent = '2026-12-01T00:00:00.000Z';
  const bucket = {
    name: 'example.appspot.com',
    projectId: 'example',
    getFiles: async () => [[
      fakeFile('users/owner-1/subtitles/m1/hash', old),
      fakeFile('users/owner-1/subtitles/missing/hash', old),
      fakeFile('users/owner-1/learning/missing/current', old),
      fakeFile('users/owner-1/learning/m2/current', old),
      fakeFile('users/owner-1/learning/recent/current', recent),
      fakeFile('users/owner-1/assets/missing/hash', old),
      fakeFile('users/another/subtitles/missing/hash', old),
    ]],
  };
  const report = await buildStorageGcDryRun({
    db, bucket, uid, nowMs: Date.parse('2026-12-08T00:00:00.000Z'),
  });
  assert.equal(report.mode, 'dry-run');
  assert.equal(report.scannedObjectCount, 7);
  assert.deepEqual(report.candidates.map((item) => item.path), [
    'users/owner-1/subtitles/missing/hash',
    'users/owner-1/learning/missing/current',
  ]);
  assert.equal(report.candidates[0].generation, '10');
  assert.equal(report.candidates[0].referenceCount, 0);
});

test('dry-run refuses invalid scope and short grace period', async () => {
  const bucket = { getFiles: async () => [[]] };
  const db = fakeDb({}, []);
  await assert.rejects(buildStorageGcDryRun({ db, bucket, uid: '../all' }), /valid owner UID/);
  await assert.rejects(buildStorageGcDryRun({ db, bucket, uid: 'owner', minAgeDays: 1 }), /between 30 and 3650/);
});

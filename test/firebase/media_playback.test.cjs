const assert = require('node:assert/strict');
const test = require('node:test');
const { createMediaPlaybackHandler, verifiedMediaPath } = require(
  '../../firebase-functions/src/media/media-playback.cjs',
);

const version = 'a'.repeat(64);
const path = `users/owner/assets/asset/${version}`;
const data = { materialId: 'lesson', sha256: version };
const owner = { uid: 'owner', token: {} };
const reader = { uid: 'reader', token: { elpReadOnlyOwnerUid: 'owner' } };
const material = {
  ownerId: 'owner', materialId: 'lesson', audioAssetId: 'asset',
  schemaVersion: 1, status: 'cloudReady', assetSha256: version,
  mediaType: 'audio/mp4', byteLength: 16, storagePath: path,
};
const asset = {
  ownerId: 'owner', assetId: 'asset', sha256: version, schemaVersion: 1,
  mediaType: 'audio/mp4', byteLength: 16, storagePath: path,
};

function fixture({ lesson = material, media = asset, deleted = false } = {}) {
  const docs = {
    'users/owner/materials/lesson': lesson,
    'users/owner/mediaAssets/asset': media,
    'users/owner/libraryChanges/materialDeleted_lesson': deleted ? {} : undefined,
  };
  const ref = (prefix) => ({
    path: prefix,
    doc: (id) => ref(prefix + '/' + id),
    collection: (name) => ref(prefix + '/' + name),
  });
  const snapshot = ({ path }) => ({
    exists: docs[path] !== undefined,
    data: () => docs[path],
  });
  const db = {
    collection: ref,
    runTransaction: (fn) => fn({
      get: async (doc) => snapshot(doc),
      getAll: async (...refs) => refs.map(snapshot),
    }),
  };
  const calls = [];
  const handle = createMediaPlaybackHandler({
    verifyMaterial: (...args) => verifiedMediaPath(db, ...args),
    signRead: async (...args) => {
      calls.push(args);
      return 'https://example.test/short-lived';
    },
    clock: () => 100,
  });
  return { handle, calls };
}

test('only the owner can stream a verified private material', async () => {
  const { handle, calls } = fixture();
  assert.equal((await handle({ auth: owner, data })).url, 'https://example.test/short-lived');
  await assert.rejects(handle({ auth: reader, data }), { code: 'not-found' });
  assert.deepEqual(calls, [[path, 3600100]]);
});

test('anonymous, unrelated UID, injected paths and obsolete versions are refused', async () => {
  const { handle, calls } = fixture();
  await assert.rejects(handle({ data }), { code: 'unauthenticated' });
  await assert.rejects(handle({ auth: { uid: 'other', token: {} }, data }), { code: 'not-found' });
  await assert.rejects(handle({ auth: reader, data: { ...data, storagePath: path } }),
    { code: 'invalid-argument' });
  await assert.rejects(handle({ auth: owner, data: { ...data, sha256: 'b'.repeat(64) } }),
    { code: 'failed-precondition' });
  assert.deepEqual(calls, []);
});

test('deleted materials and inconsistent asset records are never signed', async () => {
  const deleted = fixture({ deleted: true });
  await assert.rejects(deleted.handle({ auth: owner, data }), { code: 'not-found' });
  assert.deepEqual(deleted.calls, []);
  const corrupt = fixture({ media: { ...asset, byteLength: 17 } });
  await assert.rejects(corrupt.handle({ auth: owner, data }), { code: 'failed-precondition' });
  assert.deepEqual(corrupt.calls, []);
});

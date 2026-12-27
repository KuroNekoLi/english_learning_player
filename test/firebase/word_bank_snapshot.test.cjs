'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const { buildWordBankSnapshot, publishWordBankSnapshot, chunkId } = require('../../firebase-functions/src/sync_v3/schemas/word-bank-snapshot.cjs');
const { SNAPSHOT_SAFE_BYTES, firestoreDocumentSizeBytes } = require('../../firebase-functions/src/sync_v3/schemas/account-snapshot.cjs');
const generation = 'a'.repeat(32);
const uid = 'owner';
const word = (id, payload = '') => ({ id, fields: { schemaVersion: 1, ownerId: uid, word: id, payload, revision: 1, savedAtMs: 10, opId: 'b'.repeat(32) } });
const context = { id: 'c'.repeat(64), fields: { schemaVersion: 1, ownerId: uid, word: 'alpha', contextId: 'c'.repeat(64), payload: '{}' } };
const input = { uid, revision: 5, generation, words: [word('alpha', 'x'.repeat(350000)), word('beta', 'y'.repeat(350000)), word('gamma', 'z'.repeat(350000)), word('delta')], contexts: [context] };
test('word bank snapshot chunks preserve entries and respect byte budget', () => {
  const { manifest, chunks } = buildWordBankSnapshot(input);
  assert.equal(manifest.entryCount, 5);
  assert.ok(chunks.length > 1);
  assert.equal(manifest.chunkCount, chunks.length);
  for (const chunk of chunks) {
    assert.ok(firestoreDocumentSizeBytes(['users', uid, 'snapshots', 'wordBank', 'wordBankChunks', chunkId(generation, chunk.index)], chunk) <= SNAPSHOT_SAFE_BYTES);
    assert.equal(chunk.revision, 5);
  }
  assert.deepEqual(chunks.flatMap(c => c.entries).map(e => e.record), [...input.words.map(w => w.fields), context.fields]);
});
test('word bank snapshot rejects duplicates and foreign owner; empty baseline is valid', () => {
  assert.throws(() => buildWordBankSnapshot({...input, words: [word('alpha'), word('alpha')]}), /Duplicate/);
  const foreign = word('alpha'); foreign.fields.ownerId = 'other';
  assert.throws(() => buildWordBankSnapshot({...input, words: [foreign]}), /Invalid/);
  assert.equal(buildWordBankSnapshot({...input, words: [], contexts: []}).manifest.chunkCount, 0);
});
function harness({failBatch = false, changeRevision = false} = {}) {
  const statePath = 'users/owner/syncV2/state';
  const manifestPath = 'users/owner/snapshots/wordBank';
  const docs = new Map([[statePath, {catalogReady: true, wordBankRevision: 0, wordBankV2Revision: 5}]]);
  const snap = value => ({exists: value !== undefined, data: () => value});
  const db = {
    doc: path => ({path}),
    collection: path => ({path, collection: true}),
    runTransaction: async callback => {
      const pending = [];
      const result = await callback({
        get: async ref => ref.collection ? {docs: (ref.path.endsWith('/wordBank') ? input.words : input.contexts).map(w => ({id: w.id, data: () => w.fields}))} : snap(docs.get(ref.path)),
        set: (ref, value) => pending.push([ref.path, value])
      });
      for (const [path, value] of pending) docs.set(path, value);
      return result;
    },
    batch: () => {
      const pending = [];
      return {create: (ref, value) => pending.push([ref.path, value]), commit: async () => {
        if (failBatch) throw Error('batch failure');
        for (const [path, value] of pending) docs.set(path, value);
        if (changeRevision) docs.set(statePath, {catalogReady: true, wordBankRevision: 0, wordBankV2Revision: 6});
      }};
    }
  };
  return {db, docs, statePath, manifestPath, FieldValue: {serverTimestamp: () => 1}};
}
test('manifest activates only after every chunk is published', async () => {
  const h = harness();
  const manifest = await publishWordBankSnapshot({...h, uid});
  assert.equal(h.docs.get(h.statePath).wordBankReady, true);
  assert.equal(h.docs.get(h.statePath).wordBankRevision, 0);
  assert.equal(h.docs.get(h.statePath).wordBankV2Revision, 5);
  assert.deepEqual(h.docs.get(h.manifestPath), manifest);
  for (let i = 0; i < manifest.chunkCount; i++) {
    assert.ok(h.docs.has(h.manifestPath + '/wordBankChunks/' + chunkId(manifest.generation, i)));
  }
});
test('failed or stale publication never activates a baseline', async () => {
  for (const options of [{failBatch:true}, {changeRevision:true}]) {
    const h = harness(options);
    await assert.rejects(publishWordBankSnapshot({...h, uid}));
    assert.equal(h.docs.has(h.manifestPath), false);
    assert.notEqual(h.docs.get(h.statePath).wordBankReady, true);
  }
});

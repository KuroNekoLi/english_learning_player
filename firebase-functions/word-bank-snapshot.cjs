'use strict';

const { randomUUID } = require('node:crypto');
const { SNAPSHOT_SAFE_BYTES, firestoreDocumentSizeBytes, firestoreValueBytes } = require('./account-snapshot.cjs');

const MAX_CHUNKS = 10000;
// A publisher cannot activate an abandoned generation after its cleanup window.
const MAX_PUBLICATION_MS = 60 * 60 * 1000;
const OWNER = /^[A-Za-z0-9_-]{1,128}$/;
const WORD = /^[a-z]+(['’][a-z]+)*$/u;
const HASH = /^[a-f0-9]{64}$/;
const GENERATION = /^[a-f0-9]{32}$/;

function validateRecord(uid, scope, id, record) {
  if (!record || record.schemaVersion !== 1 || record.ownerId !== uid ||
      typeof record.word !== 'string' || record.word.length > 128 || !WORD.test(record.word) ||
      typeof record.payload !== 'string' || Buffer.byteLength(record.payload, 'utf8') > 500000) {
    throw new TypeError('Invalid word bank snapshot source record.');
  }
  if (scope === 'wordBank') {
    if (record.word !== id || !Number.isSafeInteger(record.revision) || record.revision < 1 ||
        !Number.isSafeInteger(record.savedAtMs) || record.savedAtMs < 1 ||
        typeof record.opId !== 'string' || !/^[a-f0-9]{32}$/.test(record.opId)) {
      throw new TypeError('Invalid word bank snapshot word.');
    }
  } else if (scope === 'wordContexts') {
    if (!HASH.test(id) || record.contextId !== id || record.payload.length === 0) {
      throw new TypeError('Invalid word bank snapshot context.');
    }
  } else {
    throw new TypeError('Invalid word bank snapshot scope.');
  }
  return { scope, id, record };
}

function buildWordBankSnapshot({ uid, revision, generation, words, contexts }) {
  if (typeof uid !== 'string' || !OWNER.test(uid) || !Number.isSafeInteger(revision) || revision < 0 ||
      !GENERATION.test(generation) || !Array.isArray(words) || !Array.isArray(contexts)) {
    throw new TypeError('Invalid word bank snapshot envelope.');
  }
  const chunks = [];
  const seen = new Set();
  const manifest = { schemaVersion: 1, ownerId: uid, revision, generation,
    chunkCount: 0, entryCount: 0 };
  function emptyChunk() {
    return { schemaVersion: 1, ownerId: uid, revision, generation,
      index: chunks.length, entries: [] };
  }
  let current = emptyChunk();
  const path = () => ['users', uid, 'snapshots', 'wordBank', 'wordBankChunks',
    chunkId(generation, current.index)];
  let bytes = firestoreDocumentSizeBytes(path(), current);
  function flush() {
    if (current.entries.length === 0) return;
    if (chunks.length >= MAX_CHUNKS || firestoreDocumentSizeBytes(path(), current) > SNAPSHOT_SAFE_BYTES) {
      throw new RangeError('Word bank snapshot exceeds chunk capacity.');
    }
    chunks.push(current);
    current = emptyChunk();
    bytes = firestoreDocumentSizeBytes(path(), current);
  }
  for (const [scope, docs] of [['wordBank', words], ['wordContexts', contexts]]) {
    for (const { id, fields } of docs) {
      const key = scope + ':' + id;
      if (seen.has(key)) throw new TypeError('Duplicate word bank snapshot entry.');
      seen.add(key);
      const entry = validateRecord(uid, scope, id, fields);
      const size = firestoreValueBytes(entry);
      if (bytes + size > SNAPSHOT_SAFE_BYTES) flush();
      if (bytes + size > SNAPSHOT_SAFE_BYTES) throw new RangeError('Word bank entry exceeds chunk budget.');
      current.entries.push(entry);
      bytes += size;
      manifest.entryCount++;
    }
  }
  flush();
  manifest.chunkCount = chunks.length;
  return { manifest, chunks };
}

function chunkId(generation, index) {
  return generation + '-' + String(index).padStart(6, '0');
}

// Capture after the V2 journal projector is live, using a consistent read.
// The projector appends even before readiness; publication CAS detects a
// concurrent projected revision, and delayed triggers remain in the tail. Immutable
// generations are published only after every bounded chunk has been written.
// A partially written generation never becomes a readable baseline manifest.
async function publishWordBankSnapshot({ db, FieldValue, uid, maxChunks = MAX_CHUNKS }) {
  if (typeof uid !== 'string' || !OWNER.test(uid)) throw new TypeError('Invalid owner.');
  const startedAt = Date.now();
  const root = 'users/' + uid;
  const stateRef = db.doc(root + '/syncV2/state');
  const manifestRef = db.doc(root + '/snapshots/wordBank');
  const captured = await db.runTransaction(async tx => {
    const [state, words, contexts] = await Promise.all([
      tx.get(stateRef), tx.get(db.collection(root + '/wordBank')),
      tx.get(db.collection(root + '/wordContexts')),
    ]);
    if (!state.exists || state.data().catalogReady !== true ||
        !Number.isSafeInteger(state.data().wordBankV2Revision ?? 0)) {
      throw new Error('Sync V2 state is not ready.');
    }
    const records = query => query.docs.map(doc => ({ id: doc.id, fields: doc.data() }));
    return { uid, revision: state.data().wordBankV2Revision ?? 0,
      generation: randomUUID().replaceAll('-', ''), words: records(words), contexts: records(contexts) };
  }, { readOnly: true });
  const { manifest, chunks } = buildWordBankSnapshot(captured);
  if (chunks.length > maxChunks) throw new Error("Word bank baseline exceeds publication limit.");
  // Ten 700 KiB documents stay below the 10 MiB commit request limit.
  for (let start = 0; start < chunks.length; start += 10) {
    const batch = db.batch();
    for (const chunk of chunks.slice(start, start + 10)) {
      batch.create(db.doc(root + '/snapshots/wordBank/wordBankChunks/' +
        chunkId(manifest.generation, chunk.index)), chunk);
    }
    await batch.commit();
  }
  await db.runTransaction(async tx => {
    const [state, previous] = await Promise.all([tx.get(stateRef), tx.get(manifestRef)]);
    if (Date.now() - startedAt >= MAX_PUBLICATION_MS ||
        !state.exists || (state.data().wordBankV2Revision ?? 0) !== manifest.revision ||
        (previous.exists && previous.data().revision > manifest.revision)) {
      throw new Error('Word bank changed during snapshot publication; retry after draining writers.');
    }
    tx.set(manifestRef, manifest);
    tx.set(stateRef, { ...state.data(), wordBankV2Revision: manifest.revision, wordBankReady: true, updatedAt: FieldValue.serverTimestamp() });
  });
  return manifest;
}

module.exports = { buildWordBankSnapshot, publishWordBankSnapshot, chunkId, validateRecord, MAX_PUBLICATION_MS };

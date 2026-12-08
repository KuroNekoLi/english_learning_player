'use strict';

const assert = require('node:assert/strict');
const test = require('node:test');
const { createJournalWriter, operation } = require('../../firebase-functions/sync-delta.cjs');

const serverTimestamp = Symbol('serverTimestamp');
const FieldValue = { serverTimestamp: () => serverTimestamp };

function snapshot(path, exists, updateTime) {
  return {
    exists,
    ref: { path },
    updateTime: updateTime ? { toDate: () => new Date(updateTime) } : undefined,
  };
}

function createHarness() {
  const documents = new Map();
  const writes = [];
  const db = {
    doc(path) {
      return { path };
    },
    async runTransaction(callback) {
      const pending = [];
      const transaction = {
        async get(ref) {
          return { exists: documents.has(ref.path), data: () => documents.get(ref.path) };
        },
        create(ref, data) {
          if (documents.has(ref.path)) throw new Error('already exists');
          pending.push([ref.path, data]);
        },
        set(ref, data) {
          pending.push([ref.path, data]);
        },
      };
      const result = await callback(transaction);
      for (const [path, data] of pending) {
        documents.set(path, data);
        writes.push([path, data]);
      }
      return result;
    },
  };
  return { db, documents, writes };
}

test('maps Firestore before/after snapshots to create, update, and delete', () => {
  assert.equal(operation(snapshot('x', false), snapshot('x', true)), 'create');
  assert.equal(operation(snapshot('x', true), snapshot('x', true)), 'update');
  assert.equal(operation(snapshot('x', true), snapshot('x', false)), 'delete');
});

test('journal writer appends a payload-only invalidation and de-duplicates retries', async () => {
  const { db, documents, writes } = createHarness();
  const writeJournal = createJournalWriter({ db, FieldValue });
  const event = {
    id: 'cloud-event-1',
    params: { uid: 'owner_1', materialId: 'lesson_1' },
    data: {
      before: snapshot('users/owner_1/materials/lesson_1', false),
      after: snapshot('users/owner_1/materials/lesson_1', true, '2026-12-04T00:00:00Z'),
    },
  };

  await writeJournal(event, 'materials', 'lesson_1', 'lesson_1');
  await writeJournal(event, 'materials', 'lesson_1', 'lesson_1');

  assert.equal(writes.length, 1);
  const [[path, record]] = [...documents.entries()];
  assert.match(path, /^users\/owner_1\/syncChanges\/materials\/events\/[a-f0-9]{64}$/);
  assert.equal(record.ownerId, 'owner_1');
  assert.equal(record.entityId, 'lesson_1');
  assert.equal(record.materialId, 'lesson_1');
  assert.equal(record.operation, 'create');
  assert.equal(record.createdAt, serverTimestamp);
  assert.equal('title' in record, false);
  assert.equal('payload' in record, false);
  assert.equal('storagePath' in record, false);
});

test('journal writer records deletes and supports apostrophes in word IDs', async () => {
  const { db, documents } = createHarness();
  const writeJournal = createJournalWriter({ db, FieldValue });
  await writeJournal({
    id: 'cloud-event-delete',
    params: { uid: 'owner_1', wordId: "don't" },
    data: {
      before: snapshot('users/owner_1/wordBank/don\'t', true, '2026-12-04T00:00:00Z'),
      after: snapshot('users/owner_1/wordBank/don\'t', false),
    },
  }, 'wordBank', "don't");

  assert.equal([...documents.values()][0].operation, 'delete');
  assert.equal([...documents.values()][0].entityId, "don't");
});

test('invalid owner or entity scope is rejected before any write', async () => {
  const { db, writes } = createHarness();
  const writeJournal = createJournalWriter({ db, FieldValue });
  const event = {
    id: 'event',
    params: { uid: 'owner', materialId: 'm' },
    data: {
      before: snapshot('users/owner/materials/m', false),
      after: snapshot('users/owner/materials/m', true),
    },
  };
  await assert.rejects(() => writeJournal(event, 'unknown', 'm'), /Invalid sync journal source identity/);
  await assert.rejects(() => writeJournal({ ...event, params: { uid: '../owner' } }, 'materials', 'm'));
  assert.equal(writes.length, 0);
});

test('word bank V2 sequence and payload are atomic, idempotent and authoritative', async () => {
  const { db, documents, writes } = createHarness();
  const writeJournal = createJournalWriter({ db, FieldValue });
  const root = 'users/owner_1';
  const statePath = root + '/syncV2/state';
  const wordPath = root + '/wordBank/example';
  documents.set(statePath, { epoch: 3, wordBankRevision: 0, wordBankReady: false, catalogRevision: 17 });
  const canonical = { schemaVersion: 1, ownerId: 'owner_1', word: 'example',
    payload: '', revision: 2, savedAtMs: 100, opId: 'new' };
  documents.set(wordPath, canonical);
  const event = {
    id: 'late-event', params: { uid: 'owner_1' },
    data: { before: snapshot(wordPath, false), after: snapshot(wordPath, true) },
  };
  await writeJournal(event, 'wordBank', 'example');
  await writeJournal(event, 'wordBank', 'example');
  const first = documents.get(root + '/syncV2/wordBankEvents/items/e0000000000000001');
  assert.equal(first.sequence, 1);
  assert.deepEqual(first.payload.record, canonical);
  assert.equal(first.operation, 'upsert');
  assert.equal(documents.get(statePath).wordBankV2Revision, 1);
  assert.equal(documents.get(statePath).wordBankRevision, 0);
  assert.equal(documents.get(statePath).wordBankReady, false);
  assert.equal(documents.get(statePath).catalogRevision, 17);
  assert.equal(writes.length, 3);
  documents.delete(wordPath);
  await writeJournal({...event, id: 'new-delete'}, 'wordBank', 'example');
  const second = documents.get(root + '/syncV2/wordBankEvents/items/e0000000000000002');
  assert.equal(second.operation, 'delete');
  assert.equal(second.payload.record, null);
  assert.equal(documents.get(statePath).wordBankV2Revision, 2);
  assert.equal(documents.get(statePath).wordBankRevision, 0);
});

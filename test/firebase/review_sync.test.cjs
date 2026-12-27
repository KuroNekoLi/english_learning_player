'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const {
  createV3ReviewProjector,
  validateReviewCard,
  validateReviewLog,
  validateHabitDay,
} = require('../../firebase-functions/src/sync_v3/review.cjs');

const UID = 'alice';
const CARD_ID = 'a'.repeat(64);
const LOG_ID = '11111111-2222-3333-4444-555555555555';
const OP_ID = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee';

function fakeFirestore(seed = {}) {
  const store = new Map(Object.entries(seed));
  const db = {
    store,
    doc: (p) => ({ path: p }),
    runTransaction: async (fn) => {
      const tx = {
        get: async (ref) => ({
          exists: store.has(ref.path),
          data: () => store.get(ref.path),
        }),
        create: (ref, data) => {
          if (store.has(ref.path)) throw new Error('Already exists: ' + ref.path);
          store.set(ref.path, data);
        },
        set: (ref, data) => {
          store.set(ref.path, data);
        },
      };
      return fn(tx);
    },
  };
  return db;
}

const FieldValue = { serverTimestamp: () => 'SERVER_TS' };

test('projects review card, log, and habit day with monotonic sequence and receipt dedupe', async () => {
  const card = {
    schemaVersion: 1,
    ownerId: UID,
    cardId: CARD_ID,
    sourceKind: 'newsroom_vocab',
    sourceKey: 'vocab/2026-12-26/xyz',
    payloadJson: JSON.stringify({ term: 'enacted a law' }),
    dueAtMs: 1735200000000,
    revision: 1,
    updatedAtMs: 1735200000000,
    opId: OP_ID,
  };
  const log = {
    schemaVersion: 1,
    ownerId: UID,
    logId: LOG_ID,
    cardId: CARD_ID,
    rating: 3,
    contextType: 'revisit_new',
    assisted: false,
    slowed: false,
    reviewedAtMs: 1735200000000,
  };
  const habit = {
    schemaVersion: 1,
    ownerId: UID,
    localDay: '2026-12-26',
    listeningSeconds: 320,
    reviewsDone: 3,
    articlesDone: 1,
    goalMinutes: 5,
    updatedAtMs: 1735200000000,
  };
  const db = fakeFirestore({
    [`users/${UID}/reviewCards/${CARD_ID}`]: card,
    [`users/${UID}/reviewLogs/${LOG_ID}`]: log,
    [`users/${UID}/habitDays/2026-12-26`]: habit,
  });
  const project = createV3ReviewProjector({ db, FieldValue });

  const r1 = await project({ uid: UID, eventId: 'evt-1', scope: 'reviewCards', id: CARD_ID });
  assert.equal(r1.sequence, 1);
  assert.equal(r1.duplicate, false);

  const dup = await project({ uid: UID, eventId: 'evt-1', scope: 'reviewCards', id: CARD_ID });
  assert.equal(dup.duplicate, true);
  assert.equal(dup.sequence, 1);

  const r2 = await project({ uid: UID, eventId: 'evt-2', scope: 'reviewLogs', id: LOG_ID });
  assert.equal(r2.sequence, 2);

  const r3 = await project({ uid: UID, eventId: 'evt-3', scope: 'habitDays', id: '2026-12-26' });
  assert.equal(r3.sequence, 3);

  const state = db.store.get(`users/${UID}/syncV3/reviewState`);
  assert.equal(state.domain, 'review');
  assert.equal(state.protocolVersion, 3);
  assert.equal(state.revision, 3);
});

test('validators reject cross-owner payloads and invalid ratings/dates', () => {
  assert.throws(() => validateReviewCard(UID, CARD_ID, { ownerId: 'bob', schemaVersion: 1, cardId: CARD_ID }));
  assert.throws(() => validateReviewLog(UID, LOG_ID, {
    schemaVersion: 1, ownerId: UID, logId: LOG_ID, cardId: CARD_ID,
    rating: 5, contextType: 'vocab_recall', assisted: false, slowed: false, reviewedAtMs: 1000,
  }));
  assert.throws(() => validateHabitDay(UID, 'bad-day', {
    schemaVersion: 1, ownerId: UID, localDay: 'bad-day',
    listeningSeconds: 0, reviewsDone: 0, articlesDone: 0, goalMinutes: 5, updatedAtMs: 1000,
  }));
});

test('firestore.rules enforces append-only reviewLogs, owner isolation, and server-only reviewState', () => {
  const rules = fs.readFileSync(path.join(__dirname, '../../firestore.rules'), 'utf8');
  assert.match(rules, /match \/users\/\{uid\}\/reviewCards\/\{cardId\}/);
  assert.match(rules, /match \/users\/\{uid\}\/reviewLogs\/\{logId\}/);
  assert.match(rules, /allow update, delete: if false;/);
  assert.match(rules, /match \/users\/\{uid\}\/habitDays\/\{localDay\}/);
  assert.match(rules, /request\.resource\.data\.reviewsDone >= resource\.data\.reviewsDone/);
  assert.match(rules, /match \/users\/\{uid\}\/syncV3\/reviewState/);
});

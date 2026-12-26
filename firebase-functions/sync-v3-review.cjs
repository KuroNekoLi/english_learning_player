'use strict';

const { createHash } = require('node:crypto');

const ID = /^[A-Za-z0-9_-]{1,128}$/;
const SHA64 = /^[a-f0-9]{64}$/;
const UUID = /^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i;
const DAY_KEY = /^\d{4}-\d{2}-\d{2}$/;
const VALID_KINDS = new Set(['newsroom_vocab', 'newsroom_sentence', 'word_bank']);
const hash = (value) => createHash('sha256').update(value).digest('hex');

function validateReviewCard(uid, cardId, data) {
  if (!data || data.schemaVersion !== 1 || data.ownerId !== uid || data.cardId !== cardId) {
    throw new TypeError('Invalid review card ownership.');
  }
  if (!SHA64.test(cardId) || !VALID_KINDS.has(data.sourceKind)) {
    throw new TypeError('Invalid review card identity.');
  }
  if (typeof data.sourceKey !== 'string' || !data.sourceKey || data.sourceKey.length > 512) {
    throw new TypeError('Invalid review card sourceKey.');
  }
  if (typeof data.payloadJson !== 'string' || !data.payloadJson || data.payloadJson.length > 32768) {
    throw new TypeError('Invalid review card payload.');
  }
  if (!Number.isSafeInteger(data.dueAtMs) || data.dueAtMs < 0) {
    throw new TypeError('Invalid review card dueAtMs.');
  }
  if (!Number.isSafeInteger(data.revision) || data.revision < 1) {
    throw new TypeError('Invalid review card revision.');
  }
  if (!Number.isSafeInteger(data.updatedAtMs) || data.updatedAtMs < 0) {
    throw new TypeError('Invalid review card updatedAtMs.');
  }
  if (typeof data.opId !== 'string' || !UUID.test(data.opId)) {
    throw new TypeError('Invalid review card opId.');
  }
  return {
    cardId,
    sourceKind: data.sourceKind,
    sourceKey: data.sourceKey,
    payloadJson: data.payloadJson,
    dueAtMs: data.dueAtMs,
    revision: data.revision,
    updatedAtMs: data.updatedAtMs,
    opId: data.opId,
  };
}

function validateReviewLog(uid, logId, data) {
  if (!data || data.schemaVersion !== 1 || data.ownerId !== uid || data.logId !== logId) {
    throw new TypeError('Invalid review log ownership.');
  }
  if (!UUID.test(logId) || !SHA64.test(data.cardId || '')) {
    throw new TypeError('Invalid review log identity.');
  }
  if (!Number.isInteger(data.rating) || data.rating < 1 || data.rating > 4) {
    throw new TypeError('Invalid review log rating.');
  }
  if (typeof data.contextType !== 'string' || !data.contextType || data.contextType.length > 64) {
    throw new TypeError('Invalid review log contextType.');
  }
  if (typeof data.assisted !== 'boolean' || typeof data.slowed !== 'boolean') {
    throw new TypeError('Invalid review log flags.');
  }
  if (!Number.isSafeInteger(data.reviewedAtMs) || data.reviewedAtMs <= 0) {
    throw new TypeError('Invalid review log timestamp.');
  }
  return {
    logId,
    cardId: data.cardId,
    rating: data.rating,
    contextType: data.contextType,
    assisted: data.assisted,
    slowed: data.slowed,
    reviewedAtMs: data.reviewedAtMs,
  };
}

function validateHabitDay(uid, localDay, data) {
  if (!data || data.schemaVersion !== 1 || data.ownerId !== uid || data.localDay !== localDay) {
    throw new TypeError('Invalid habit day ownership.');
  }
  if (!DAY_KEY.test(localDay)) {
    throw new TypeError('Invalid habit day key.');
  }
  for (const field of ['listeningSeconds', 'reviewsDone', 'articlesDone', 'updatedAtMs']) {
    if (!Number.isSafeInteger(data[field]) || data[field] < 0) {
      throw new TypeError(`Invalid habit day ${field}.`);
    }
  }
  if (!Number.isSafeInteger(data.goalMinutes) || data.goalMinutes < 1 || data.goalMinutes > 120) {
    throw new TypeError('Invalid habit day goalMinutes.');
  }
  return {
    localDay,
    listeningSeconds: data.listeningSeconds,
    reviewsDone: data.reviewsDone,
    articlesDone: data.articlesDone,
    goalMinutes: data.goalMinutes,
    updatedAtMs: data.updatedAtMs,
  };
}

/**
 * Self-contained Sync V3 projector for the `review` domain.
 * Maintains monotonic revision and idempotent receipt checks under
 * `users/{uid}/syncV3/reviewState` without touching existing Sync V3 domains.
 */
function createV3ReviewProjector({ db, FieldValue }) {
  return async ({ uid, eventId, scope, id }) => {
    if (!ID.test(uid || '')) throw new TypeError('Invalid owner scope.');
    if (!['reviewCards', 'reviewLogs', 'habitDays'].includes(scope)) {
      throw new TypeError('Invalid review scope.');
    }
    if (typeof eventId !== 'string' || !eventId) throw new TypeError('Invalid eventId.');
    if (typeof id !== 'string' || !id || id.includes('/')) throw new TypeError('Invalid entity id.');

    const statePath = `users/${uid}/syncV3/reviewState`;
    const receiptPath = `${statePath}/receipts/${hash(eventId)}`;
    const sourcePath = `users/${uid}/${scope}/${id}`;

    return db.runTransaction(async (tx) => {
      const receiptRef = db.doc(receiptPath);
      const stateRef = db.doc(statePath);
      const sourceRef = db.doc(sourcePath);

      const [receiptSnap, stateSnap, sourceSnap] = await Promise.all([
        tx.get(receiptRef),
        tx.get(stateRef),
        tx.get(sourceRef),
      ]);
      if (receiptSnap.exists) {
        return { duplicate: true, sequence: receiptSnap.data().sequence };
      }

      const prevState = stateSnap.exists
        ? stateSnap.data()
        : { protocolVersion: 3, domain: 'review', generation: 1, revision: 0, ready: true };
      const nextSeq = prevState.revision + 1;
      const eventPath = `${statePath}/events/g${prevState.generation}-e${String(nextSeq).padStart(16, '0')}`;

      if (!sourceSnap.exists) {
        tx.create(receiptRef, {
          eventIdHash: hash(eventId),
          sequence: prevState.revision,
          ignored: true,
          createdAt: FieldValue.serverTimestamp(),
        });
        return { duplicate: false, ignored: true, sequence: prevState.revision };
      }

      const data = sourceSnap.data();
      const record = scope === 'reviewCards'
        ? validateReviewCard(uid, id, data)
        : scope === 'reviewLogs'
          ? validateReviewLog(uid, id, data)
          : validateHabitDay(uid, id, data);

      tx.create(db.doc(eventPath), {
        protocolVersion: 3,
        domain: 'review',
        generation: prevState.generation,
        sequence: nextSeq,
        entityScope: scope,
        entityId: id,
        operation: 'upsert',
        record,
        createdAt: FieldValue.serverTimestamp(),
      });
      tx.set(stateRef, {
        protocolVersion: 3,
        domain: 'review',
        generation: prevState.generation,
        revision: nextSeq,
        ready: true,
        updatedAt: FieldValue.serverTimestamp(),
      });
      tx.create(receiptRef, {
        eventIdHash: hash(eventId),
        sequence: nextSeq,
        ignored: false,
        createdAt: FieldValue.serverTimestamp(),
      });
      return { duplicate: false, sequence: nextSeq };
    });
  };
}

module.exports = {
  validateReviewCard,
  validateReviewLog,
  validateHabitDay,
  createV3ReviewProjector,
};

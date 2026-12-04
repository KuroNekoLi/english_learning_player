'use strict';

const { createHash } = require('node:crypto');
const {
  MAX_FIRESTORE_DOCUMENT_BYTES,
  firestoreDocumentSizeBytes,
} = require('./account-snapshot.cjs');

function validateProgressSnapshot(snapshot) {
  if (!snapshot || snapshot.schemaVersion !== 1 ||
      !Number.isSafeInteger(snapshot.epoch) || snapshot.epoch < 1 ||
      !Number.isSafeInteger(snapshot.revision) || snapshot.revision < 0 ||
      snapshot.highWater !== snapshot.revision || !Array.isArray(snapshot.entries)) {
    throw new TypeError('Invalid sparse progress snapshot envelope.');
  }
  const ids = new Set();
  for (const entry of snapshot.entries) {
    if (!entry || typeof entry.materialId !== 'string' ||
        !/^[A-Za-z0-9_-]{1,128}$/.test(entry.materialId) ||
        !Number.isSafeInteger(entry.revision) || entry.revision < 1 ||
        !entry.checkpoint || typeof entry.checkpoint !== 'object' ||
        Array.isArray(entry.checkpoint) || ids.has(entry.materialId)) {
      throw new TypeError('Invalid sparse progress snapshot entry.');
    }
    ids.add(entry.materialId);
  }
  return snapshot;
}

function applyProgressSnapshot(snapshot, materialId, operation, canonical) {
  if (!/^[A-Za-z0-9_-]{1,128}$/.test(materialId) ||
      !['upsert', 'delete'].includes(operation)) {
    throw new TypeError('Invalid sparse progress mutation.');
  }
  const entries = snapshot.entries.filter((entry) => entry.materialId !== materialId);
  if (operation === 'upsert') {
    if (!canonical || canonical.revision < 1 ||
        !canonical.checkpoint || canonical.checkpoint.materialId !== materialId) {
      throw new TypeError('Invalid canonical progress document.');
    }
    entries.push({
      materialId,
      revision: canonical.revision,
      checkpoint: canonical.checkpoint,
    });
    entries.sort((left, right) => left.materialId.localeCompare(right.materialId));
  }
  return validateProgressSnapshot({
    ...snapshot,
    entries,
  });
}

function createProgressSnapshotProjector({ db, FieldValue }) {
  return async function project(event) {
    const uid = event.params?.uid;
    const materialId = event.params?.materialId;
    if (typeof uid !== 'string' || !/^[A-Za-z0-9_-]{1,128}$/.test(uid) ||
        typeof materialId !== 'string' || !/^[A-Za-z0-9_-]{1,128}$/.test(materialId) ||
        typeof event.id !== 'string' || !event.id) {
      throw new TypeError('Invalid sparse progress projector event.');
    }
    const after = event.data?.after;
    const before = event.data?.before;
    if (!after || !before) throw new Error('Missing progress source snapshots.');
    const operation = after.exists ? 'upsert' : 'delete';
    const canonical = after.exists ? after.data() : null;
    const receiptId = createHash('sha256').update(event.id).digest('hex');
    const snapshotRef = db.doc(`users/${uid}/snapshots/progress`);
    const stateRef = db.doc(`users/${uid}/syncV2/state`);
    const receiptRef = db.doc(`users/${uid}/syncV2/progressReceipts/${receiptId}`);
    return db.runTransaction(async (tx) => {
      const [receipt, snapshotDoc, stateDoc] = await Promise.all([
        tx.get(receiptRef), tx.get(snapshotRef), tx.get(stateRef),
      ]);
      if (receipt.exists) return receipt.data().sequence;
      if (!snapshotDoc.exists || !stateDoc.exists || stateDoc.data().progressReady !== true) {
        const error = new Error('Progress snapshot requires completed backfill.');
        error.code = 'progress_snapshot_not_ready';
        throw error;
      }
      const current = validateProgressSnapshot(snapshotDoc.data());
      const state = stateDoc.data();
      if (current.epoch !== state.epoch || current.highWater !== state.progressRevision) {
        throw new Error('Progress snapshot and Sync State are inconsistent.');
      }
      const sequence = state.progressRevision + 1;
      const next = applyProgressSnapshot(current, materialId, operation, canonical);
      next.revision = sequence;
      next.highWater = sequence;
      const bytes = firestoreDocumentSizeBytes(
        ['users', uid, 'snapshots', 'progress'],
        next,
      );
      if (bytes > MAX_FIRESTORE_DOCUMENT_BYTES) {
        const error = new RangeError('Sparse progress snapshot exceeds Firestore document limit.');
        error.code = 'progress_snapshot_requires_storage';
        error.documentBytes = bytes;
        throw error;
      }
      const eventId = `e${String(sequence).padStart(16, '0')}`;
      tx.set(snapshotRef, next);
      tx.set(stateRef, { ...state, progressRevision: sequence, updatedAt: FieldValue.serverTimestamp() });
      tx.create(db.doc(`users/${uid}/syncV2/progressEvents/items/${eventId}`), {
        protocolVersion: 2,
        epoch: current.epoch,
        sequence,
        entityScope: 'progress',
        entityId: materialId,
        operation,
        payload: operation === 'upsert' ? next.entries.find((entry) => entry.materialId === materialId) : { materialId },
        createdAt: FieldValue.serverTimestamp(),
      });
      tx.create(receiptRef, { sequence, eventId: event.id });
      return sequence;
    });
  };
}

module.exports = {
  applyProgressSnapshot,
  createProgressSnapshotProjector,
  validateProgressSnapshot,
};

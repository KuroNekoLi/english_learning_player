'use strict';

const { createHash } = require('node:crypto');
const { isDeepStrictEqual } = require('node:util');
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

function applyProgressSnapshot(snapshot, materialId, operation, canonical, options = {}) {
  if (!/^[A-Za-z0-9_-]{1,128}$/.test(materialId) ||
      !['upsert', 'delete'].includes(operation)) {
    throw new TypeError('Invalid sparse progress mutation.');
  }
  const existing = snapshot.entries.find((entry) => entry.materialId === materialId);
  if (!options.authoritative && operation === 'upsert' && existing && canonical &&
      existing.revision > canonical.revision) {
    return snapshot;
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
    const receiptId = createHash('sha256').update(event.id).digest('hex');
    const snapshotRef = db.doc(`users/${uid}/snapshots/progress`);
    const stateRef = db.doc(`users/${uid}/syncV2/state`);
    const receiptRef = db.doc(`users/${uid}/syncV2/progressReceipts/items/${receiptId}`);
    const sourceRef = db.doc(`users/${uid}/progress/${materialId}`);
    return db.runTransaction(async (tx) => {
      const [receipt, snapshotDoc, stateDoc, sourceDoc] = await Promise.all([
        tx.get(receiptRef), tx.get(snapshotRef), tx.get(stateRef), tx.get(sourceRef),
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
      // Trigger payloads can arrive late or out of order (including around
      // delete/re-create). Project the authoritative source visible inside the
      // transaction instead of replaying the possibly stale event image.
      const operation = sourceDoc.exists ? 'upsert' : 'delete';
      const canonical = sourceDoc.exists ? sourceDoc.data() : null;
      const existing = current.entries.find((entry) => entry.materialId === materialId);
      const unchanged = operation === 'delete'
        ? existing == null
        : existing != null && existing.revision === canonical.revision &&
          isDeepStrictEqual(existing.checkpoint, canonical.checkpoint);
      if (unchanged) {
        tx.create(receiptRef, { sequence: current.highWater, eventId: event.id, ignored: true });
        return current.highWater;
      }
      const sequence = state.progressRevision + 1;
      const next = applyProgressSnapshot(current, materialId, operation, canonical, { authoritative: true });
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

const SNAPSHOT_OWNER_ID = /^[A-Za-z0-9_-]{1,128}$/;

function buildSparseProgressSnapshot({ epoch, progressRevision, progress }) {
  const entries = [...progress].map((document) => {
    if (!document || !SNAPSHOT_OWNER_ID.test(document.id) ||
        !Number.isSafeInteger(document.fields?.revision) || document.fields.revision < 1 ||
        !document.fields.checkpoint || document.fields.checkpoint.materialId !== document.id) {
      throw new TypeError('Backfill found an invalid canonical progress document.');
    }
    return {
      materialId: document.id,
      revision: document.fields.revision,
      checkpoint: document.fields.checkpoint,
    };
  }).sort((a, b) => a.materialId.localeCompare(b.materialId));
  return validateProgressSnapshot({
    schemaVersion: 1,
    epoch,
    revision: progressRevision,
    highWater: progressRevision,
    entries,
  });
}

module.exports = {
  applyProgressSnapshot,
  buildSparseProgressSnapshot,
  createProgressSnapshotProjector,
  validateProgressSnapshot,
};

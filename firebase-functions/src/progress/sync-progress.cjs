'use strict';

const { isReadOnlyLogin } = require('../auth/access.cjs');
const {
  PROGRESS_STATES,
  isValidId,
  isSafeIntAtLeast,
  sha256Hex,
} = require('../shared/validators.cjs');

function parseProgressOperation(uid, data, HttpsError) {
  if (
    !isValidId(uid) ||
    !isValidId(data?.opId) ||
    !data?.payload ||
    typeof data.payload !== 'object' ||
    Array.isArray(data.payload)
  ) {
    throw new HttpsError('invalid-argument', 'Invalid progress operation.');
  }
  const value = data.payload;
  if (value.ownerId !== uid) {
    throw new HttpsError('permission-denied', 'The operation belongs to another account.');
  }
  if (
    value.schemaVersion !== 1 ||
    !isValidId(value.materialId) ||
    !isValidId(value.deviceId) ||
    !isValidId(value.sessionId) ||
    !isSafeIntAtLeast(value.positionMs, 0) ||
    !PROGRESS_STATES.has(value.state) ||
    !isSafeIntAtLeast(value.sequence, 1) ||
    !isSafeIntAtLeast(value.baseRevision, 0)
  ) {
    throw new HttpsError('invalid-argument', 'Invalid checkpoint.');
  }
  const checkpoint = {
    schemaVersion: 1,
    ownerId: uid,
    materialId: value.materialId,
    deviceId: value.deviceId,
    sessionId: value.sessionId,
    positionMs: value.positionMs,
    state: value.state,
    sequence: value.sequence,
    baseRevision: value.baseRevision,
  };
  let resolution;
  if ('resolveCandidateId' in value) {
    if (
      !isValidId(value.resolveCandidateId) ||
      !isSafeIntAtLeast(value.observedCanonicalRevision, 1) ||
      value.observedCanonicalRevision !== value.baseRevision ||
      typeof value.useCandidatePosition !== 'boolean'
    ) {
      throw new HttpsError('invalid-argument', 'Invalid conflict resolution.');
    }
    resolution = {
      resolveCandidateId: value.resolveCandidateId,
      observedCanonicalRevision: value.observedCanonicalRevision,
      useCandidatePosition: value.useCandidatePosition,
    };
  }
  const payload = { ...checkpoint, ...resolution };
  if (
    Object.keys(value).length !== Object.keys(payload).length ||
    sha256Hex(JSON.stringify(payload)) !== data.payloadHash
  ) {
    throw new HttpsError('invalid-argument', 'Invalid payload hash.');
  }
  return { checkpoint, resolution };
}

function createSyncProgressHandler({ db, FieldValue, HttpsError }) {
  return async (request) => {
    const uid = request.auth?.uid;
    if (!uid) throw new HttpsError('unauthenticated', 'Sign in to sync progress.');
    if (isReadOnlyLogin(request.auth.token)) {
      throw new HttpsError('permission-denied', 'Password sign-in is read-only.');
    }
    const { checkpoint, resolution } = parseProgressOperation(uid, request.data, HttpsError);
    const { opId, payloadHash } = request.data;
    const user = db.collection('users').doc(uid);
    const canonical = user.collection('progress').doc(checkpoint.materialId);
    const receipt = user.collection('progressReceipts').doc(opId);
    const streamId = sha256Hex(JSON.stringify([checkpoint.deviceId, checkpoint.sessionId]));
    const stream = canonical.collection('streams').doc(streamId);
    const candidateId = resolution?.resolveCandidateId ?? streamId;
    const candidate = canonical.collection('candidates').doc(candidateId);

    return db.runTransaction(async (tx) => {
      const previous = (await tx.get(receipt)).data();
      if (previous) {
        if (previous.payloadHash !== payloadHash) {
          throw new HttpsError('invalid-argument', 'Operation ID was already used.');
        }
        return previous.result;
      }
      const current = (await tx.get(canonical)).data();
      const highWater = (await tx.get(stream)).data()?.sequence ?? 0;
      const selected = resolution ? (await tx.get(candidate)).data() : null;
      const revision = current?.revision ?? 0;
      let result = {
        status: 'ignoredStale',
        canonicalRevision: revision,
        canonicalCheckpoint: current?.checkpoint ?? null,
      };

      if (checkpoint.sequence > highWater) {
        tx.set(stream, { sequence: checkpoint.sequence });
        if (resolution) {
          const choice = resolution.useCandidatePosition
            ? selected?.checkpoint
            : current?.checkpoint;
          if (
            selected &&
            choice &&
            revision === resolution.observedCanonicalRevision &&
            choice.positionMs === checkpoint.positionMs &&
            choice.state === checkpoint.state
          ) {
            tx.delete(candidate);
            result = acceptIfChanged();
          } else {
            result = { ...result, status: 'conflict', candidateId };
          }
        } else if (
          current?.checkpoint?.positionMs === checkpoint.positionMs &&
          current?.checkpoint?.state === checkpoint.state
        ) {
          result = unchangedCanonical();
        } else if (checkpoint.baseRevision === revision) {
          result = accept();
        } else {
          tx.set(candidate, { checkpoint, createdAt: FieldValue.serverTimestamp() });
          result = { ...result, status: 'conflict', candidateId };
        }
      }
      tx.set(receipt, { payloadHash, result, createdAt: FieldValue.serverTimestamp() });
      return result;

      function accept() {
        const canonicalRevision = revision + 1;
        tx.set(canonical, {
          revision: canonicalRevision,
          checkpoint,
          updatedAt: FieldValue.serverTimestamp(),
        });
        return { status: 'accepted', canonicalRevision, canonicalCheckpoint: checkpoint };
      }

      function acceptIfChanged() {
        return current?.checkpoint?.positionMs === checkpoint.positionMs &&
            current?.checkpoint?.state === checkpoint.state
          ? unchangedCanonical()
          : accept();
      }

      function unchangedCanonical() {
        return {
          status: 'accepted',
          canonicalRevision: revision,
          canonicalCheckpoint: current.checkpoint,
        };
      }
    });
  };
}

module.exports = { parseProgressOperation, createSyncProgressHandler };

'use strict';
const { createHash } = require('node:crypto');
const { domainPaths, initialDomainState, MAX_ATTEMPTS, PLATFORM_OWNER } = require('./sync-v3-domain.cjs');
const { splitCatalogSnapshot, partitionPath } = require('./sync-v3-catalog-partitions.cjs');
const { buildSparseProgressSnapshot } = require('./account-snapshot-backfill.cjs');
const { buildBaseline } = require('./sync-v3-word-bank-baseline.cjs');

const ID = /^[A-Za-z0-9_-]{1,128}$/;

async function ensureUserSyncV3Bootstrap({ db, FieldValue, uid }) {
  if (typeof uid !== 'string' || !ID.test(uid) || uid === PLATFORM_OWNER) {
    throw new TypeError('Invalid user bootstrap scope.');
  }
  const catalogPaths = domainPaths(uid, 'catalog');
  const progressPaths = domainPaths(uid, 'progress');
  const wordBankPaths = domainPaths(uid, 'wordBank');

  const manifestRef = db.doc(catalogPaths.manifest);
  const catalogStateRef = db.doc(catalogPaths.state);
  const progressStateRef = db.doc(progressPaths.state);
  const wordBankStateRef = db.doc(wordBankPaths.state);

  const [m0, c0, p0, w0] = await Promise.all([
    manifestRef.get(),
    catalogStateRef.get(),
    progressStateRef.get(),
    wordBankStateRef.get(),
  ]);
  if (
    m0.exists && m0.data()?.protocolVersion === 3 && m0.data()?.status === 'ACTIVE' &&
    c0.exists && c0.data()?.ready === true &&
    p0.exists && p0.data()?.ready === true &&
    w0.exists && w0.data()?.ready === true
  ) {
    return { status: 'already_ready' };
  }

  const emptyCatalog = {
    schemaVersion: 1,
    epoch: 1,
    revision: 0,
    highWater: 0,
    materials: [],
    folders: [],
    standaloneSubtitles: [],
    tombstones: [],
  };
  const split = splitCatalogSnapshot({ uid, snapshot: emptyCatalog, generation: 1, count: 1 });
  const catalogPartPath = partitionPath(uid, 1, 0, 1);
  const progressSnapshot = buildSparseProgressSnapshot({ epoch: 1, progressRevision: 0, progress: [] });
  const progressSnapPath = progressPaths.snapshot(1);
  const baselineId = createHash('sha256').update(`empty-baseline-v3:${uid}`).digest('hex').slice(0, 32);
  const wordBaseline = buildBaseline({
    uid,
    syncGeneration: 1,
    revision: 0,
    words: [],
    contexts: [],
    baselineId,
  });
  const wordManifestPath = `${wordBankPaths.state}/baselines/${baselineId}`;

  return db.runTransaction(async (tx) => {
    const [m, c, cSnap, p, pSnap, w, wBase] = await Promise.all([
      tx.get(manifestRef),
      tx.get(catalogStateRef),
      tx.get(db.doc(catalogPartPath)),
      tx.get(progressStateRef),
      tx.get(db.doc(progressSnapPath)),
      tx.get(wordBankStateRef),
      tx.get(db.doc(wordManifestPath)),
    ]);
    let created = 0;
    if (!m.exists) {
      tx.create(manifestRef, {
        protocolVersion: 3,
        status: 'ACTIVE',
        createdAt: FieldValue.serverTimestamp(),
      });
      created++;
    }
    if (!cSnap.exists) {
      tx.create(db.doc(catalogPartPath), split.parts[0]);
      created++;
    }
    if (!c.exists) {
      tx.create(catalogStateRef, {
        ...initialDomainState('catalog', 1),
        partitionCount: 1,
        ready: true,
        updatedAt: FieldValue.serverTimestamp(),
      });
      created++;
    }
    if (!pSnap.exists) {
      tx.create(db.doc(progressSnapPath), progressSnapshot);
      created++;
    }
    if (!p.exists) {
      tx.create(progressStateRef, {
        ...initialDomainState('progress', 1),
        ready: true,
        updatedAt: FieldValue.serverTimestamp(),
      });
      created++;
    }
    if (!wBase.exists) {
      tx.create(db.doc(wordManifestPath), wordBaseline.manifest);
      created++;
    }
    if (!w.exists) {
      tx.create(wordBankStateRef, {
        ...initialDomainState('wordBank', 1),
        baselineId,
        baselineRevision: 0,
        ready: true,
        updatedAt: FieldValue.serverTimestamp(),
      });
      created++;
    }
    return { status: created > 0 ? 'bootstrapped' : 'already_ready' };
  }, { maxAttempts: MAX_ATTEMPTS });
}

module.exports = { ensureUserSyncV3Bootstrap };

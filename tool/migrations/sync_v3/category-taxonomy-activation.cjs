'use strict';
const { PROJECT, verifyProductionGate } = require('./sync-v3-production-gate.cjs');
const { readBootstrapPlan } = require('../../../firebase-functions/src/explorer/category-taxonomy.cjs');

async function activateProductionCategorySnapshot({
  db, repoRoot, coordinatorHost, identityFile, evidence, expectedPlanHash, expectedGateHash,
}) {
  if (db.projectId !== PROJECT || process.env.FIRESTORE_EMULATOR_HOST || process.env.FIREBASE_STORAGE_EMULATOR_HOST) {
    throw new Error('Incorrect production database.');
  }
  if (!/^[a-f0-9]{64}$/.test(expectedPlanHash ?? '') || !/^[a-f0-9]{64}$/.test(expectedGateHash ?? '')) {
    throw new Error('Reviewed category plan and gate hashes required.');
  }
  const opts = { repoRoot, coordinatorHost, identityFile, evidence, categoryCutover: true };
  const gate = await verifyProductionGate(opts);
  if (!gate.ok || gate.binding !== expectedGateHash) {
    throw new Error('Production category freeze gate rejected.');
  }
  return db.runTransaction(async (tx) => {
    const plan = await readBootstrapPlan({ db, tx, uid: gate.uid });
    if (plan.planHash !== expectedPlanHash) throw new Error('Production category plan changed.');
    const fresh = await verifyProductionGate(opts);
    if (!fresh.ok || fresh.binding !== expectedGateHash || fresh.uid !== gate.uid) {
      throw new Error('Production category authority changed.');
    }
    tx.create(plan.ref, plan.next);
    return { status: 'CATEGORY_ACTIVATED_FROZEN', planHash: plan.planHash, ...plan.proof };
  }, { maxAttempts: 1 });
}

module.exports = { activateProductionCategorySnapshot };

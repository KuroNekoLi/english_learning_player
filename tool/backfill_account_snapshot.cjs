'use strict';

const path = require('node:path');
const functionsDir = path.resolve(__dirname, '../firebase-functions');
const { initializeApp } = require(require.resolve('firebase-admin/app', { paths: [functionsDir] }));
const { getFirestore, FieldValue } = require(require.resolve('firebase-admin/firestore', { paths: [functionsDir] }));
const { createAccountSnapshotBackfill } = require('../firebase-functions/src/sync_v3/schemas/progress-snapshot.cjs');

function flag(name) { return process.argv.includes(`--${name}`); }
function argument(name) {
  const prefix = `--${name}=`;
  const item = process.argv.find((value) => value.startsWith(prefix));
  return item?.slice(prefix.length);
}

async function main() {
  const uid = argument('uid');
  const projectId = argument('project') || process.env.GCLOUD_PROJECT;
  if (!uid || !projectId) {
    throw new Error('Usage: node tool/backfill_account_snapshot.cjs --project=ID --uid=UID --confirm-maintenance --confirm-projectors-drained');
  }
  if (!flag('confirm-maintenance') || !flag('confirm-projectors-drained')) {
    throw new Error('Backfill requires explicit confirmation that account writes are paused and projector work is drained.');
  }
  const app = initializeApp({ projectId }, `elp-snapshot-backfill-${Date.now()}`);
  try {
    const db = getFirestore(app);
    const result = await createAccountSnapshotBackfill({ db, FieldValue })(uid);
    console.log(JSON.stringify({ projectId, ...result }));
  } finally {
    await app.delete();
  }
}

main().catch((error) => {
  console.error(`Account Snapshot backfill failed: ${error.message}`);
  process.exitCode = 1;
});

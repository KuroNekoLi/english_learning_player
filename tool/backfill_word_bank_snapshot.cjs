'use strict';
const path = require('node:path');
const functionsDir = path.resolve(__dirname, '../firebase-functions');
const { initializeApp, deleteApp } = require(require.resolve('firebase-admin/app', { paths: [functionsDir] }));
const { getFirestore, FieldValue } = require(require.resolve('firebase-admin/firestore', { paths: [functionsDir] }));
const { publishWordBankSnapshot } = require('../firebase-functions/src/sync_v3/schemas/word-bank-snapshot.cjs');
const argument = name => process.argv.find(value => value.startsWith('--' + name + '='))?.split('=').slice(1).join('=');
async function main() {
  const uid = argument('uid'), projectId = argument('project');
  const online = process.argv.includes('--confirm-v2-projectors-live');
  const drained = process.argv.includes('--confirm-maintenance') && process.argv.includes('--confirm-projectors-drained');
  if (!uid || !projectId || (!online && !drained)) {
    throw new Error('Usage: node tool/backfill_word_bank_snapshot.cjs --project=ID --uid=UID --confirm-v2-projectors-live (or --confirm-maintenance --confirm-projectors-drained)');
  }
  const app = initializeApp({ projectId }, 'elp-word-bank-snapshot-' + Date.now());
  try {
    const result = await publishWordBankSnapshot({ db: getFirestore(app), FieldValue, uid });
    console.log(JSON.stringify({ projectId, revision: result.revision,
      chunks: result.chunkCount, entries: result.entryCount }));
  } finally { await deleteApp(app); }
}
main().catch(error => { console.error('Word bank snapshot failed: ' + error.message); process.exitCode = 1; });

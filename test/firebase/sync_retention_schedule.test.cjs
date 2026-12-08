'use strict';
const assert = require('node:assert/strict');
const { test } = require('node:test');
const { runRetentionPreview } = require('../../firebase-functions/sync-retention-schedule.cjs');
test('disabled mode never reads Firestore; unknown mode fails closed', async () => {
  const db = { runTransaction() { throw Error('unexpected read'); } };
  assert.deepEqual(await runRetentionPreview({db,mode:'off'}),{status:'disabled'});
  await assert.rejects(runRetentionPreview({db,mode:'invalid',uid:'owner'}),/Unsupported retention mode/);
  await assert.rejects(runRetentionPreview({db,mode:'preview',uid:''}),/explicitly configured/);
});

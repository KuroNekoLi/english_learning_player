'use strict';
const assert = require('node:assert/strict');
const test = require('node:test');
const { Firestore, FieldValue } = require('../../firebase-functions/node_modules/@google-cloud/firestore');
const { publishWordBankSnapshot } = require('../../firebase-functions/word-bank-snapshot.cjs');

test('V2 word and context triggers, snapshot publication and legacy compatibility', {
  timeout: 60000,
  skip: process.env.ELP_RUN_FIREBASE_TEST !== '1',
}, async () => {
  const projectId = 'demo-english-learning-player';
  const firestorePort = Number(process.env.ELP_FIREBASE_FIRESTORE_EMULATOR_PORT || 8081);
  const db = new Firestore({projectId, host: '127.0.0.1:' + firestorePort, ssl: false});
  try {
    const uid = 'word-bank-v2-emulator-' + Date.now();
    const user = db.collection('users').doc(uid);
    const state = user.collection('syncV2').doc('state');
    await state.set({epoch: 2, catalogRevision: 0, progressRevision: 0, wordBankRevision: 0, catalogReady:true, progressReady:true});
    const word = user.collection('wordBank').doc('example');
    const wordData = {schemaVersion:1, ownerId:uid, word:'example', payload:'{}', savedAtMs:100, revision:1, opId:'a'.repeat(32)};
    const contextId = 'c'.repeat(64);
    await word.set(wordData);
    async function waitRevision(target) {
      const deadline = Date.now() + 20000;
      do {
        const v = (await state.get()).data();
        assert.equal(v.wordBankRevision, 0, 'legacy cursor must remain unchanged');
        if (v.wordBankV2Revision === target) return v;
        await new Promise(resolve => setTimeout(resolve, 200));
      } while (Date.now() < deadline);
      assert.fail('V2 projector did not advance to ' + target);
    }
    await waitRevision(1);
    const manifest = await publishWordBankSnapshot({db, FieldValue, uid});
    assert.equal(manifest.revision, 1);
    assert.equal(manifest.entryCount, 1);
    assert.equal((await state.get()).data().wordBankReady, true);
    await user.collection('wordContexts').doc(contextId).set({schemaVersion:1, ownerId:uid, word:'example', contextId, payload:'{}'});
    await waitRevision(2);
    await word.update({payload:'', revision:2, opId:'b'.repeat(32)});
    await waitRevision(3);
    const rows = (await user.collection('syncV2').doc('wordBankEvents').collection('items').where('sequence','>',1).orderBy('sequence').get()).docs.map(d=>d.data());
    assert.deepEqual(rows.map(r=>r.sequence),[2,3]);
    assert.equal(rows[0].entityScope,'wordContexts');
    assert.equal(rows[1].payload.record.payload,'');
    const chunk = await user.collection('snapshots').doc('wordBank').collection('wordBankChunks').doc(manifest.generation + '-000000').get();
    assert.equal(chunk.data().revision,1);
  } finally { await db.terminate(); }
});

'use strict';
const assert = require('node:assert/strict');
const test = require('node:test');
const { Firestore, FieldValue, Timestamp } = require('../../firebase-functions/node_modules/@google-cloud/firestore');
const { publishWordBankSnapshot } = require('../../firebase-functions/word-bank-snapshot.cjs');
const { runWordBankRetention } = require('../../firebase-functions/word-bank-retention.cjs');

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
    // Seed an established journal tail without issuing 102 canonical mutations.
    // The first three events above are real Functions-triggered writes.
    const events=user.collection('syncV2').doc('wordBankEvents').collection('items');
    const batch=db.batch();
    for(let sequence=4;sequence<=105;sequence++){
      const id='e'+String(sequence).padStart(16,'0');
      batch.create(events.doc(id),{...rows[1],sequence,createdAt:Timestamp.now()});
    }
    batch.update(state,{wordBankV2Revision:105});
    await batch.commit();
    const canonicalBefore=await word.get();
    const future=Date.now()+31*86400000;
    const options={db,FieldValue,uid,nowMs:future,logger:{info(){}}};
    const preview=await runWordBankRetention({...options,mode:'preview'});
    assert.equal(preview.compact,true);
    assert.equal((await events.get()).size,105);
    const compacted=await runWordBankRetention({...options,mode:'apply'});
    assert.equal(compacted.status,'compacted');
    assert.equal(compacted.snapshotRevision,105);
    assert.equal(compacted.deletedEvents,0);
    assert.equal((await events.get()).size,105);
    const manifestRef=user.collection('snapshots').doc('wordBank');
    const latest=(await manifestRef.get()).data();
    assert.equal(latest.revision,105);
    assert.equal(latest.entryCount,2);
    assert.notEqual(latest.generation,manifest.generation);
    const young=await runWordBankRetention({...options,nowMs:Date.now(),mode:'apply'});
    assert.equal(young.status,'no_candidates');
    assert.equal((await chunk.ref.get()).exists,true);
    const applied=await runWordBankRetention({...options,mode:'apply'});
    assert.equal(applied.deletedEvents,5);
    assert.equal(applied.deletedChunks,1);
    assert.equal((await events.get()).size,100);
    assert.equal((await chunk.ref.get()).exists,false);
    const active=manifestRef.collection('wordBankChunks').doc(latest.generation+'-000000');
    assert.equal((await active.get()).exists,true);
    assert.deepEqual((await word.get()).data(),canonicalBefore.data());
    assert.equal((await user.collection('wordContexts').get()).size,1);
    const finalState=(await state.get()).data();
    assert.equal(finalState.epoch,2);
    assert.equal(finalState.wordBankRevision,0);
    assert.equal(finalState.wordBankV2Revision,105);
    assert.equal((await user.collection('syncChanges').doc('wordBank').collection('events').get()).size,2);
    assert.equal((await runWordBankRetention({...options,mode:'apply'})).status,'no_candidates');
    // Inject a corrupt active baseline and a stale orphan in this disposable emulator.
    await active.delete();
    await chunk.ref.create(chunk.data());
    await assert.rejects(runWordBankRetention({...options,mode:'apply'}),/baseline is incomplete/);
    assert.equal((await chunk.ref.get()).exists,true);
    assert.equal((await events.get()).size,100);

  } finally { await db.terminate(); }
});

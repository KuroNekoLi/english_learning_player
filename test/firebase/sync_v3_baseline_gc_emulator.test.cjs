'use strict';
const {test}=require('node:test');
const assert=require('node:assert/strict');
const {randomUUID}=require('node:crypto');
const {domainPaths}=require('../../firebase-functions/src/sync_v3/domain.cjs');
const {buildV3Backfill}=require('../../tool/migrations/sync_v3/sync-v3-backfill.cjs');
const {createV3WordBankProjector}=require('../../firebase-functions/src/sync_v3/word-bank.cjs');
const {publishWordBankBaseline}=require('../../firebase-functions/src/sync_v3/word-bank-baseline.cjs');
const {collectWordBaselines,markerPath,buildMarker,RETIRED_GRACE_MS,STAGING_GRACE_MS}=require('../../firebase-functions/src/sync_v3/baseline-gc.cjs');
const {chunkId}=require('../../firebase-functions/src/sync_v3/schemas/word-bank-snapshot.cjs');
const enabled=!!process.env.FIRESTORE_EMULATOR_HOST;
test('GC retires baseline, protects active and resumes bounded partial staging cleanup',{skip:!enabled,timeout:90000},async()=>{
  assert.match(process.env.FIRESTORE_EMULATOR_HOST,/^(localhost|127\.0\.0\.1):\d+$/);
  const {Firestore,FieldValue}=require('@google-cloud/firestore');
  const db=new Firestore({projectId:'demo-elp-wp37'}),uid='gc-'+randomUUID(),root='users/'+uid+'/',paths=domainPaths(uid,'wordBank');
  const opts={db,FieldValue,uid},oldId='a'.repeat(32);
  const get=async p=>(await db.doc(p).get()).data();
  try{
    const word={schemaVersion:1,ownerId:uid,word:'example',payload:'{}',revision:1,savedAtMs:1,opId:'a'.repeat(32)};
    const built=await buildV3Backfill({uid,generations:{catalog:1,progress:1,wordBank:1},wordBaselineId:oldId,sourceRows:[{path:'wordBank/example',fields:word}]});
    const initial=db.batch();
    for(const d of built.documents)initial.create(db.doc(d.path),d.path.endsWith('State')?{...d.data,ready:true}:d.data);
    initial.create(db.doc(root+'wordBank/example'),word);
    await initial.commit();
    const projector=createV3WordBankProjector({...opts,logger:{info(){}}});
    await db.doc(root+'wordBank/example').update({revision:2,opId:'b'.repeat(32)});
    await projector({id:'word1',params:{uid,word:'example'}},'wordBank');
    const now=Date.now();
    await publishWordBankBaseline({...opts,minimumTail:1,now:()=>now});
    const state=await get(paths.state),activeId=state.baselineId,oldBase=paths.state+'/baselines/'+oldId,activeBase=paths.state+'/baselines/'+activeId;
    assert.notEqual(activeId,oldId);
    assert.equal((await get(markerPath(paths,oldId))).status,'RETIRED');
    assert.equal((await get(markerPath(paths,activeId))).status,'ACTIVE');
    assert.equal((await collectWordBaselines({...opts,mode:'apply',nowMs:now+1})).deletedChunks,0);
    const before=(await db.doc(paths.state).get()).updateTime,oldChunk=oldBase+'/chunks/'+chunkId(oldId,0);
    const preview=await collectWordBaselines({...opts,mode:'preview',nowMs:now+RETIRED_GRACE_MS+1});
    assert.equal(preview.results[0].candidateChunks,1);
    assert.ok(await get(oldChunk));
    const applied=await collectWordBaselines({...opts,mode:'apply',nowMs:now+RETIRED_GRACE_MS+1});
    assert.equal(applied.deletedChunks,1);assert.equal(await get(oldBase),undefined);assert.equal(await get(oldChunk),undefined);
    assert.equal((await get(markerPath(paths,oldId))).status,'DELETED');
    assert.ok(await get(activeBase));assert.ok(await get(activeBase+'/chunks/'+chunkId(activeId,0)));
    // Simulate interrupted staging: sparse chunks and no manifest. GC advances
    // by explicit chunk index, never scans or deletes unrelated paths.
    const abandoned='c'.repeat(32),base=paths.state+'/baselines/'+abandoned;
    const marker=buildMarker(uid,{generation:abandoned,syncGeneration:1,revision:1,chunkCount:12,digest:'d'.repeat(64)},now);
    await db.doc(markerPath(paths,abandoned)).create(marker);
    const batch=db.batch();
    for(const i of [0,2,9,11])batch.create(db.doc(base+'/chunks/'+chunkId(abandoned,i)),{protocolVersion:3,ownerId:uid,generation:abandoned,syncGeneration:1,revision:1,index:i,entries:[]});
    await batch.commit();
    const run=()=>collectWordBaselines({...opts,mode:'apply',nowMs:now+STAGING_GRACE_MS+1});
    assert.equal((await run()).deletedChunks,3);
    assert.equal((await get(markerPath(paths,abandoned))).nextIndex,10);
    assert.ok(await get(base+'/chunks/'+chunkId(abandoned,11)));
    assert.equal((await run()).deletedChunks,1);
    assert.equal((await get(markerPath(paths,abandoned))).status,'DELETED');
    assert.equal((await run()).deletedChunks,0);
    // An unknown orphan is not treated as safe to delete.
    const untracked=paths.state+'/baselines/'+'e'.repeat(32)+'/chunks/untracked';
    await db.doc(untracked).create({fixture:true});
    await run();assert.ok(await get(untracked));
    assert.ok(before.isEqual((await db.doc(paths.state).get()).updateTime));
    assert.equal((await get(root+'wordBank/example')).revision,2);
    assert.ok(await get(paths.event(1,1)));
  }finally{await db.terminate();}
});

'use strict';
const {test}=require('node:test');
const assert=require('node:assert/strict');
const {randomUUID}=require('node:crypto');
const {setTimeout:delay}=require('node:timers/promises');
const {buildV3Backfill}=require('../../tool/migrations/sync_v3/sync-v3-backfill.cjs');
const {domainPaths}=require('../../firebase-functions/src/sync_v3/domain.cjs');
const {inboxPath,routePath}=require('../../firebase-functions/src/sync_v3/publication-inbox.cjs');
const {partitionPath,combineCatalogPartitions}=require('../../firebase-functions/src/sync_v3/catalog-partitions.cjs');
test('actual Functions emulator delivers V3 inbox, source, progress and word events without V2 writes',
  {skip:process.env.ELP_RUN_V3_TRIGGER_TEST!=='1',timeout:90000},async()=>{
  assert.match(process.env.FIRESTORE_EMULATOR_HOST??'',/^(127\.0\.0\.1|localhost):\d+$/);
  const {Firestore}=require('@google-cloud/firestore');
  const db=new Firestore({projectId:'demo-elp-wp37'}),uid='trigger-'+randomUUID(),root='users/'+uid+'/';
  const c=domainPaths(uid,'catalog'),p=domainPaths(uid,'progress'),w=domainPaths(uid,'wordBank');
  const get=async path=>(await db.doc(path).get()).data();
  async function until(label,fn){
    const end=Date.now()+25000;
    do{const value=await fn();if(value)return value;await delay(250);}while(Date.now()<end);
    throw new Error('Timed out waiting for '+label);
  }
  async function catalog(){
    const state=await get(c.state);
    const parts=await Promise.all(Array.from({length:state.partitionCount},(_,i)=>get(partitionPath(uid,state.generation,i,state.partitionCount))));
    return combineCatalogPartitions({uid,parts,generation:state.generation,count:state.partitionCount,revision:state.revision});
  }
  try{
    const built=await buildV3Backfill({uid,generations:{catalog:2,progress:3,wordBank:4},sourceRows:[],wordBaselineId:'a'.repeat(32)});
    const init=db.batch();
    for(const d of built.documents)init.create(db.doc(d.path),d.path.endsWith('State')?{...d.data,ready:true}:d.data);
    init.create(db.doc(c.manifest),{protocolVersion:3,status:'ACTIVE'});
    await init.commit();
    const material={ownerId:uid,materialId:'lesson',status:'cloudReady',title:'Lesson',audioAssetId:'asset',assetSha256:'a'.repeat(64),byteLength:100,mediaType:'audio/mpeg'};
    const paths=['materials/lesson','materials/lesson/subtitleTracks/en'];
    const values=[material,{ownerId:uid,materialId:'lesson',languageTag:'en',sha256:'b'.repeat(64),byteLength:20,revision:1,offsetMs:0}];
    const batch=db.batch(),inboxId='fixture-inbox';
    for(const [i,path] of paths.entries()){
      batch.create(db.doc(root+path),values[i]);
      batch.create(db.doc(routePath(uid,path)),{protocolVersion:3,ownerId:uid,sourcePath:path,inboxId});
    }
    batch.create(db.doc(inboxPath(uid,inboxId)),{protocolVersion:3,ownerId:uid,inboxId,materialId:'lesson',publicationId:'pub1',publicationGeneration:1,payloadHash:'a'.repeat(64),sourcePaths:paths,status:'PENDING',attempts:0,dueAtMs:0});
    await batch.commit();
    const inbox=await until('publication completed',async()=>{
      const v=await get(inboxPath(uid,inboxId));if(v?.status==='FAILED')throw Error('Inbox failed: '+v.errorCode);return v?.status==='COMPLETED'?v:null;
    });
    assert.equal(inbox.projectionSequence,1);
    assert.equal((await catalog()).materials[0].subtitleTracks.length,1);
    await db.doc(root+paths[0]).update({title:'Trigger edit'});
    await until('ordinary edit',async()=>{const v=await get(c.state);return v.revision===2;});
    assert.equal((await catalog()).materials[0].displayName,'Trigger edit');
    await Promise.all([
      db.doc(root+'progress/lesson').set({revision:1,checkpoint:{ownerId:uid,materialId:'lesson',positionMs:10}}),
      db.doc(root+'wordBank/example').set({schemaVersion:1,ownerId:uid,word:'example',payload:'{}',revision:1,savedAtMs:1,opId:'b'.repeat(32)})
    ]);
    await until('progress and word projections',async()=>(await get(p.state)).revision===1&&(await get(w.state)).revision===1);
    assert.equal((await get(p.snapshot(3))).entries[0].checkpoint.positionMs,10);
    assert.equal((await get(w.event(4,1))).entityId,'example');
    assert.equal((await get(c.state)).revision,2);
    assert.equal((await db.doc(root+'syncV2/state').get()).exists,false);
    assert.equal((await db.doc(root+'snapshots/catalog').get()).exists,false);
  }finally{await db.terminate();}
});

'use strict';
const {test}=require('node:test');
const assert=require('node:assert/strict');
const {randomUUID,createHash}=require('node:crypto');
const {domainPaths}=require('../../firebase-functions/src/sync_v3/domain.cjs');
const {buildV3Backfill}=require('../../tool/migrations/sync_v3/sync-v3-backfill.cjs');
const {createV3CatalogProjector}=require('../../firebase-functions/src/sync_v3/catalog.cjs');
const {createV3ProgressProjector}=require('../../firebase-functions/src/sync_v3/progress.cjs');
const {createV3WordBankProjector}=require('../../firebase-functions/src/sync_v3/word-bank.cjs');
const {partitionPath,combineCatalogPartitions}=require('../../firebase-functions/src/sync_v3/catalog-partitions.cjs');
test('parallel domains, bounded same-domain work, replay and late deletion', {skip:!process.env.FIRESTORE_EMULATOR_HOST,timeout:120000},async()=>{
  assert.match(process.env.FIRESTORE_EMULATOR_HOST,/^(127\.0\.0\.1|localhost):\d+$/);
  const {Firestore,FieldValue}=require('@google-cloud/firestore');
  const db=new Firestore({projectId:'demo-elp-wp37'}),uid='release-'+randomUUID(),root='users/'+uid+'/';
  const c=domainPaths(uid,'catalog'),p=domainPaths(uid,'progress'),w=domainPaths(uid,'wordBank');
  const metrics=[],logger={info(value){metrics.push(value);}};
  const opts={db,FieldValue,uid,logger};
  const cp=createV3CatalogProjector(opts),pp=createV3ProgressProjector(opts),wp=createV3WordBankProjector(opts);
  const state=async path=>(await db.doc(path).get()).data();
  const cat=async()=>{
    const s=await state(c.state),parts=await Promise.all(Array.from({length:s.partitionCount},(_,i)=>state(partitionPath(uid,s.generation,i,s.partitionCount))));
    return combineCatalogPartitions({uid,parts,generation:s.generation,count:s.partitionCount,revision:s.revision});
  };
  const ids=Array.from({length:5},(_,i)=>'lesson'+i),words=['alpha','bravo','charlie','delta','echo'];
  const jobs=ids.map((id,i)=>[
    ()=>cp({uid,eventId:'cat-'+i,targets:[{scope:'materials',id}]}),
    ()=>pp({id:'progress-'+i,params:{uid,materialId:id}}),
    ()=>wp({id:'word-'+i,params:{uid,word:words[i]}},'wordBank')
  ]);
  try{
    const built=await buildV3Backfill({uid,generations:{catalog:2,progress:3,wordBank:4},sourceRows:[],wordBaselineId:'a'.repeat(32)});
    const batch=db.batch();
    for(const d of built.documents)batch.create(db.doc(d.path),d.path.endsWith('State')?{...d.data,ready:true}:d.data);
    batch.create(db.doc(c.manifest),{protocolVersion:3,status:'ACTIVE'});
    for(const [i,id] of ids.entries()){
      batch.create(db.doc(root+'materials/'+id),{ownerId:uid,materialId:id,status:'cloudReady',title:id,audioAssetId:'asset'+i,assetSha256:createHash('sha256').update(id).digest('hex'),byteLength:100,mediaType:'audio/mpeg'});
      batch.create(db.doc(root+'progress/'+id),{revision:1,checkpoint:{ownerId:uid,materialId:id,positionMs:i+1}});
      batch.create(db.doc(root+'wordBank/'+words[i]),{schemaVersion:1,ownerId:uid,word:words[i],payload:'{}',revision:1,savedAtMs:1,opId:'b'.repeat(32)});
    }
    await batch.commit();
    // 15 logical operations simultaneously. No extra caller retry loop.
    await Promise.all(jobs.flat().map(run=>run()));
    for(const [path,g] of [[c,2],[p,3],[w,4]]){
      const s=await state(path.state);
      assert.equal(s.generation,g);assert.equal(s.revision,5);
      for(let i=1;i<=5;i++)assert.equal((await state(path.event(g,i))).sequence,i);
    }
    assert.equal((await cat()).materials.length,5);
    assert.equal((await state(p.snapshot(3))).entries.length,5);
    const initial=metrics.slice();
    metrics.length=0;
    await Promise.all(jobs.flat().map(run=>run()));
    assert.equal(metrics.length,15);
    assert.ok(metrics.every(m=>m.duplicate_event&&m.document_read_attempts===1&&m.document_write_attempts===0));
    for(const path of [c,p,w])assert.equal((await state(path.state)).revision,5);
    const replay=metrics.slice();
    await db.doc(root+'materials/'+ids[0]).delete();
    await cp({uid,eventId:'delete',targets:[{scope:'materials',id:ids[0]}]});
    await cp({uid,eventId:'late-old-delivery',targets:[{scope:'materials',id:ids[0]}]});
    assert.equal((await cat()).materials.length,4);
    assert.equal((await state(c.state)).revision,6);
    assert.equal((await state(p.state)).revision,5);assert.equal((await state(w.state)).revision,5);
    assert.equal((await db.doc(root+'syncV2/state').get()).exists,false);
    const total=(rows,key)=>rows.reduce((n,r)=>n+r[key],0);
    console.log(JSON.stringify({initial:{operations:initial.length,attempts:total(initial,'attempts'),reads:total(initial,'document_read_attempts'),writes:total(initial,'document_write_attempts'),terminalFailures:initial.filter(m=>m.result==='failure').length},replay:{operations:replay.length,reads:total(replay,'document_read_attempts'),writes:total(replay,'document_write_attempts')}}));
  }finally{await db.terminate();}
});

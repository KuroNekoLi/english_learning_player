'use strict';
const {test}=require('node:test');
const assert=require('node:assert/strict');
const {randomUUID}=require('node:crypto');
const {domainPaths}=require('../../firebase-functions/src/sync_v3/domain.cjs');
const {buildV3Backfill}=require('../../tool/migrations/sync_v3/sync-v3-backfill.cjs');
const {createV3CatalogProjector}=require('../../firebase-functions/src/sync_v3/catalog.cjs');
const {createV3ProgressProjector}=require('../../firebase-functions/src/sync_v3/progress.cjs');
const {createV3WordBankProjector}=require('../../firebase-functions/src/sync_v3/word-bank.cjs');
const {createPublicationInboxWorker,dispatchCatalogSource,inboxPath,routePath}=require('../../firebase-functions/src/sync_v3/publication-inbox.cjs');
const {createSourceRecovery}=require('../../firebase-functions/src/sync_v3/source-recovery.cjs');
const {publishWordBankBaseline,readEntries}=require('../../firebase-functions/src/sync_v3/word-bank-baseline.cjs');
const {retainDomain}=require('../../firebase-functions/src/sync_v3/retention.cjs');
const {readExplorerCatalogV3,commitExplorerCatalogV3}=require('../../firebase-functions/src/sync_v3/explorer.cjs');
const {reconcileProgressV3}=require('../../tool/migrations/sync_v3/sync-v3-progress-reconciliation.cjs');
const {chunkId}=require('../../firebase-functions/src/sync_v3/schemas/word-bank-snapshot.cjs');
const {partitionPath,combineCatalogPartitions}=require('../../firebase-functions/src/sync_v3/catalog-partitions.cjs');
const logger={info(){}};
test('V3 Firestore: real transactions, publication route timestamps, recovery, retention, baseline and Explorer', {skip:!process.env.FIRESTORE_EMULATOR_HOST,timeout:90000},async()=>{
  assert.match(process.env.FIRESTORE_EMULATOR_HOST,/^(127\.0\.0\.1|localhost):\d+$/);
  const {Firestore,FieldValue,Timestamp}=require('@google-cloud/firestore');
  const db=new Firestore({projectId:'demo-elp-wp37'}),uid='wp37-'+randomUUID(),root='users/'+uid+'/';
  const c=domainPaths(uid,'catalog'),p=domainPaths(uid,'progress'),w=domainPaths(uid,'wordBank');
  const opts={db,FieldValue,uid,logger};
  const change=(field,id,value,revision=1)=>({schemaVersion:1,ownerId:uid,field,entityId:id,value,revision,opId:randomUUID()});
  const material={ownerId:uid,materialId:'lesson',status:'cloudReady',title:'Lesson',audioAssetId:'asset',assetSha256:'a'.repeat(64),byteLength:100,mediaType:'audio/mpeg'};
  const word={schemaVersion:1,ownerId:uid,word:'example',payload:'{}',revision:1,savedAtMs:1,opId:'a'.repeat(32)};
  const initialRows=[{path:'libraryChanges/folderName_root',fields:change('folderName','root','英文學習')}];
  const state=async path=>(await db.doc(path).get()).data();
  const catalog=async()=>{
    const s=await state(c.state),parts=await Promise.all(Array.from({length:s.partitionCount},(_,i)=>state(partitionPath(uid,s.generation,i,s.partitionCount))));
    return combineCatalogPartitions({uid,parts,generation:s.generation,count:s.partitionCount,revision:s.revision});
  };
  try{
    const built=await buildV3Backfill({uid,generations:{catalog:2,progress:3,wordBank:4},sourceRows:initialRows,wordBaselineId:'f'.repeat(32)});
    const initial=db.batch();
    for(const row of initialRows)initial.create(db.doc(root+row.path),row.fields);
    for(const doc of built.documents)initial.create(db.doc(doc.path),doc.path.endsWith('State')?{...doc.data,ready:true}:doc.data);
    initial.create(db.doc(c.manifest),{protocolVersion:3,status:'ACTIVE'});
    await initial.commit();
    const projectCatalog=createV3CatalogProjector(opts);
    const paths=['materials/lesson','libraryChanges/materialFolders_lesson','materials/lesson/subtitleTracks/en'];
    const sourceData=[material,change('materialFolders','lesson','["root"]'),{ownerId:uid,materialId:'lesson',languageTag:'en',sha256:'b'.repeat(64),byteLength:20,revision:1,offsetMs:0}];
    const batch=db.batch(),inboxId='inbox1';
    for(const [i,path] of paths.entries()){
      batch.create(db.doc(root+path),sourceData[i]);
      batch.create(db.doc(routePath(uid,path)),{protocolVersion:3,ownerId:uid,sourcePath:path,inboxId});
    }
    batch.create(db.doc(inboxPath(uid,inboxId)),{protocolVersion:3,ownerId:uid,inboxId,materialId:'lesson',publicationId:'pub1',
      publicationGeneration:1,payloadHash:'a'.repeat(64),sourcePaths:paths,status:'PENDING',attempts:0,dueAtMs:0});
    await batch.commit();
    for(const path of paths){
      const after=await db.doc(root+path).get();
      assert.ok(after.updateTime.isEqual((await db.doc(routePath(uid,path)).get()).updateTime));
      assert.equal((await dispatchCatalogSource({db,uid,event:{id:path,data:{after}},relativePath:path,projectCatalog})).deferred,true);
    }
    const worker=createPublicationInboxWorker({...opts,projectCatalog});
    const result=await worker.process(uid,inboxId);
    assert.equal(result.status,'COMPLETED');assert.equal((await state(c.state)).revision,1);
    assert.equal((await catalog()).materials[0].subtitleTracks.length,1);
    const oldRoute=await db.doc(routePath(uid,paths[0])).get();
    await db.doc(root+paths[0]).update({title:'New edit'});
    const after=await db.doc(root+paths[0]).get();assert.ok(!after.updateTime.isEqual(oldRoute.updateTime));
    await dispatchCatalogSource({db,uid,event:{id:'new-edit',data:{after}},relativePath:paths[0],projectCatalog});
    assert.equal((await catalog()).materials[0].displayName,'New edit');
    const revision=await db.runTransaction(async tx=>commitExplorerCatalogV3({...opts,tx,view:await readExplorerCatalogV3({db,tx,uid}),
      writes:[[db.doc(root+'libraryChanges/materialTitle_lesson'),change('materialTitle','lesson','Explorer')]]}));
    assert.equal(revision,3);assert.equal((await catalog()).materials[0].displayName,'Explorer');
    const progressProjector=createV3ProgressProjector(opts);
    let fail=true,now=1000;
    const recovery=createSourceRecovery({...opts,now:()=>now,operations:{progress:async({uid,eventId,task,sourceRecoveryToken})=>{
      if(fail)throw Error('test fault');return progressProjector({id:eventId,params:{uid,materialId:task.id}},sourceRecoveryToken);
    }}});
    await db.doc(root+'progress/lesson').set({revision:1,checkpoint:{ownerId:uid,materialId:'lesson',positionMs:10}});
    await recovery.run(uid,'progress','p1',{id:'lesson'});fail=false;now+=2000;
    assert.equal((await recovery.recoverDue(uid,'progress'))[0].status,'COMPLETED');
    assert.equal((await state(p.state)).revision,1);
    await db.doc(root+'progress/lesson').set({revision:2,checkpoint:{ownerId:uid,materialId:'lesson',positionMs:20}});
    const preview=await reconcileProgressV3({...opts,materialIds:['lesson']});
    assert.equal(preview.changes[0].kind,'divergent');
    assert.equal((await reconcileProgressV3({...opts,materialIds:['lesson'],expectedPlanHash:preview.planHash})).sequence,2);
    const wordProjector=createV3WordBankProjector(opts);
    await db.doc(root+'wordBank/example').set(word);
    await wordProjector({id:'word1',params:{uid,word:'example'}},'wordBank');
    const publication=await publishWordBankBaseline({...opts,minimumTail:1});
    assert.equal(publication.baselineRevision,1);
    const ws=await state(w.state),base=w.state+'/baselines/'+ws.baselineId,manifest=await state(base);
    assert.equal(readEntries(uid,manifest,[await state(base+'/chunks/'+chunkId(ws.baselineId,0))]).size,1);
    // Build an explicit old synthetic tail for retention. This is not production.
    const beforeCatalog=(await db.doc(c.state).get()).updateTime;
    const pp=await state(p.snapshot(3)),retention=db.batch(),old=Timestamp.fromMillis(Date.now()-40*86400000);
    retention.update(db.doc(p.state),{revision:105});retention.set(db.doc(p.snapshot(3)),{...pp,revision:105,highWater:105});
    for(let i=1;i<=105;i++)retention.set(db.doc(p.event(3,i)),{protocolVersion:3,domain:'progress',generation:3,sequence:i,entityScope:'progress',entityId:'lesson',operation:'delete',payload:{materialId:'lesson'},createdAt:old});
    await retention.commit();
    assert.equal((await retainDomain({...opts,domain:'progress',mode:'preview'})).candidateCount,5);
    assert.equal((await retainDomain({...opts,domain:'progress',mode:'apply'})).retentionFloor,5);
    assert.equal((await db.doc(p.event(3,1)).get()).exists,false);
    assert.ok(beforeCatalog.isEqual((await db.doc(c.state).get()).updateTime));
    assert.equal((await db.doc(root+'syncV2/state').get()).exists,false);
  }finally{await db.terminate();}
});

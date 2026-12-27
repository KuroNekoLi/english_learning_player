'use strict';
const {test}=require('node:test');
const assert=require('node:assert/strict');
const {randomUUID}=require('node:crypto');
const {makeMigrationPlan,stageMigration}=require('../../tool/migrations/sync_v3/sync-v3-migration-preparation.cjs');
const {domainPaths}=require('../../firebase-functions/src/sync_v3/domain.cjs');
test('migration first-cutover preview is read-only, resumable staging verifies bytes without activation',{skip:!process.env.FIRESTORE_EMULATOR_HOST,timeout:90000},async()=>{
  assert.match(process.env.FIRESTORE_EMULATOR_HOST,/^(127\.0\.0\.1|localhost):\d+$/);
  const {Firestore}=require('@google-cloud/firestore');
  const db=new Firestore({projectId:'demo-elp-wp37'}),uid='migration-'+randomUUID(),root='users/'+uid+'/';
  const args={db,uid,generations:{catalog:2,progress:3,wordBank:4},migrationId:'a'.repeat(32)};
  const material={ownerId:uid,materialId:'lesson',status:'cloudReady',title:'Lesson',audioAssetId:'asset',assetSha256:'a'.repeat(64),byteLength:100,mediaType:'audio/mpeg'};
  const source=db.doc(root+'materials/lesson'),legacy=db.doc(root+'syncV2/state');
  const paths=domainPaths(uid,'catalog');
  try{
    await source.create(material);await legacy.create({epoch:2,catalogRevision:19});
    await db.doc(root+'libraryChanges/folderName_root').create({schemaVersion:1,ownerId:uid,field:'folderName',entityId:'root',value:'英文學習',revision:1,opId:'fixture'});
    await db.doc(root+'libraryChanges/materialFolders_lesson').create({schemaVersion:1,ownerId:uid,field:'materialFolders',entityId:'lesson',value:'["root"]',revision:1,opId:'fixture'});
    await db.doc(root+'materials/lesson/subtitleTracks/en').create({ownerId:uid,materialId:'lesson',languageTag:'en',sha256:'b'.repeat(64),byteLength:20,revision:1,offsetMs:0});
    const before=(await source.get()).updateTime,v2=(await legacy.get()).updateTime;
    const plan=await makeMigrationPlan(args);
    assert.equal(plan.metadata.counts.materials,1);
    assert.equal(plan.metadata.sourceCounts.materials,2);
    assert.equal((await db.doc(paths.manifest).get()).exists,false);
    assert.equal((await db.doc(plan.documents[0].path).get()).exists,false);
    assert.equal((await makeMigrationPlan(args)).planHash,plan.planHash);
    // Simulate interrupted staging with one identical pre-existing doc.
    await db.doc(plan.documents[0].path).create(plan.documents[0].data);
    const staged=await stageMigration({...args,plan,expectedPlanHash:plan.planHash});
    assert.equal(staged.status,'STAGED_VERIFIED');assert.equal(staged.reused,1);
    const replay=await stageMigration({...args,plan,expectedPlanHash:plan.planHash});
    assert.equal(replay.created,0);assert.equal(replay.reused,plan.documents.length);
    for(const d of ['catalog','progress','wordBank'])assert.equal((await db.doc(domainPaths(uid,d).state).get()).exists,false);
    assert.equal((await db.doc(paths.manifest).get()).exists,false);
    assert.ok(before.isEqual((await source.get()).updateTime));assert.ok(v2.isEqual((await legacy.get()).updateTime));
    await source.update({title:'Concurrent edit'});
    await assert.rejects(stageMigration({...args,plan,expectedPlanHash:plan.planHash}),/Source changed/);
    assert.equal((await db.doc(paths.manifest).get()).exists,false);
  }finally{await db.terminate();}
});

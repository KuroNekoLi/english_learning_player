'use strict';
const {test}=require('node:test');
const assert=require('node:assert/strict');
const {randomUUID}=require('node:crypto');
const {mkdtemp,writeFile,readFile,rm}=require('node:fs/promises');
const {tmpdir}=require('node:os');
const {join}=require('node:path');
const {makeMigrationPlan,stageMigration}=require('../../tool/migrations/sync_v3/sync-v3-migration-preparation.cjs');
const {captureRehearsalBackup,beginRehearsal,activateRehearsal,finishRehearsal}=require('../../tool/migrations/sync_v3/sync-v3-cutover-rehearsal.cjs');
const {domainPaths}=require('../../firebase-functions/src/sync_v3/domain.cjs');
const enabled=!!process.env.FIRESTORE_EMULATOR_HOST;
async function fixture(){
  assert.match(process.env.FIRESTORE_EMULATOR_HOST,/^(127\.0\.0\.1|localhost):\d+$/);
  const {Firestore}=require('@google-cloud/firestore');
  const db=new Firestore({projectId:'demo-elp-wp37'}),uid='cutover-'+randomUUID(),root='users/'+uid+'/';
  const dir=await mkdtemp(join(tmpdir(),'wp37-backup-'));
  try{
    const canonical=db.doc(root+'materials/lesson'),legacy=db.doc(root+'syncV2/state');
    await canonical.create({ownerId:uid,materialId:'lesson',status:'cloudReady',title:'Lesson',audioAssetId:'asset',assetSha256:'a'.repeat(64),byteLength:100,mediaType:'audio/mpeg'});
    await legacy.create({epoch:2,catalogRevision:19});
    const plan=await makeMigrationPlan({db,uid,generations:{catalog:2,progress:3,wordBank:4},migrationId:'b'.repeat(32)});
    const captured=await captureRehearsalBackup({db,uid}),file=join(dir,'fixture.json');
    await writeFile(file,JSON.stringify(captured),{flag:'wx'});
    const backup=JSON.parse(await readFile(file,'utf8'));
    await stageMigration({db,uid,plan,expectedPlanHash:plan.planHash});
    const args={db,uid,plan,backup};
    return {db,uid,root,canonical,legacy,plan,backup,args,manifest:db.doc(domainPaths(uid,'catalog').manifest),cleanup:async()=>{await db.terminate();await rm(dir,{recursive:true,force:true});}};
  }catch(e){await db.terminate();await rm(dir,{recursive:true,force:true});throw e;}
}
test('atomic activation rejects tamper, activates all domains, then frozen rollback preserves canonical/V2',{skip:!enabled,timeout:60000},async()=>{
  const f=await fixture();
  try{
    const v2=(await f.legacy.get()).updateTime,source=(await f.canonical.get()).updateTime;
    await assert.rejects(activateRehearsal(f.args),/control mismatch/);
    await beginRehearsal(f.args);
    const part=f.plan.documents[0],ref=f.db.doc(part.path);
    await ref.update({unexpected:true});
    await assert.rejects(activateRehearsal(f.args),/readback mismatch/);
    assert.equal((await f.manifest.get()).exists,false);
    for(const domain of ['catalog','progress','wordBank'])assert.equal((await f.db.doc(domainPaths(f.uid,domain).state).get()).exists,false);
    await ref.set(part.data);
    assert.equal((await activateRehearsal(f.args)).status,'ACTIVATED_FROZEN');
    const all=await f.db.getAll(f.manifest,...['catalog','progress','wordBank'].map(d=>f.db.doc(domainPaths(f.uid,d).state)));
    assert.equal(all[0].data().status,'ACTIVE');
    assert.ok(all.slice(1).every(d=>d.data().ready===true&&d.data().revision===0));
    assert.ok(all.every(d=>d.updateTime.isEqual(all[0].updateTime)));
    assert.equal((await finishRehearsal({...f.args,action:'rollback'})).status,'ROLLED_BACK_FIXTURE');
    assert.equal((await f.manifest.get()).data().status,'ROLLED_BACK');
    for(const d of ['catalog','progress','wordBank'])assert.equal((await f.db.doc(domainPaths(f.uid,d).state).get()).data().ready,false);
    assert.ok(source.isEqual((await f.canonical.get()).updateTime));assert.ok(v2.isEqual((await f.legacy.get()).updateTime));
  }finally{await f.cleanup();}
});
test('release closes rollback window, source or projection changes refuse automatic finish',{skip:!enabled,timeout:60000},async()=>{
  const f=await fixture();
  try{
    await beginRehearsal(f.args);await activateRehearsal(f.args);
    const ref=f.db.doc(domainPaths(f.uid,'progress').state);
    await ref.update({revision:1});
    await assert.rejects(finishRehearsal({...f.args,action:'rollback'}),/Domain advanced/);
    await ref.update({revision:0});
    await assert.rejects(finishRehearsal({...f.args,action:'release'}),/Domain advanced or rewritten/);
  }finally{await f.cleanup();}
});
test('untouched frozen activation can release once; tampered plan and later rollback refused',{skip:!enabled,timeout:60000},async()=>{
  const f=await fixture();
  try{
    await beginRehearsal(f.args);await activateRehearsal(f.args);
    const bad=structuredClone(f.plan);bad.metadata.states.progress.revision=1;
    await assert.rejects(finishRehearsal({...f.args,plan:bad,action:'release'}),/Plan integrity/);
    assert.equal((await finishRehearsal({...f.args,action:'release'})).status,'RELEASED_FIXTURE');
    await assert.rejects(finishRehearsal({...f.args,action:'rollback'}),/control mismatch/);
  }finally{await f.cleanup();}
});
test('source changes after staging prevent activation',{skip:!enabled,timeout:60000},async()=>{
  const f=await fixture();
  try{
    await beginRehearsal(f.args);
    await f.canonical.update({title:'Changed'});
    await assert.rejects(activateRehearsal(f.args),/Source changed/);
    assert.equal((await f.manifest.get()).exists,false);
  }finally{await f.cleanup();}
});

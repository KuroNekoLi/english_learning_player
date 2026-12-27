'use strict';
const test=require('node:test'),assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const {createHash}=require('node:crypto');
const {initializeApp,deleteApp}=require('firebase-admin/app');
const {getFirestore}=require('firebase-admin/firestore');
const {initializeTestEnvironment,assertFails}=require('@firebase/rules-unit-testing');
const {getDoc,doc,setDoc}=require('firebase/firestore');
const {publishCandidate,lookupCandidate,removeCandidate}=require('../../firebase-functions/src/content/content-vnext.cjs');
const projectId='demo-elp-content-vnext';
const host=process.env.FIRESTORE_EMULATOR_HOST;
if(!host||!/^127\.0\.0\.1:\d+$/.test(host)||process.env.GCLOUD_PROJECT!==projectId)throw Error('DEMO_FIRESTORE_EMULATOR_REQUIRED');
const fixture=JSON.parse(fs.readFileSync(path.join(__dirname,'../fixtures/content-vnext/publisher-candidate.json'),'utf8'));
const digest=v=>createHash('sha256').update(v).digest('hex');
function scoped(scope,ownerId,releaseId){
  const m=JSON.parse(fixture.manifestJson);
  Object.assign(m,{scope,ownerId,releaseId});
  const manifestJson=JSON.stringify(m);
  return {...fixture,manifestJson,manifestSha256:digest(manifestJson)};
}
const ref=b=>JSON.parse(b.manifestJson);
const opts=(expectedGeneration,generation)=>({expectedGeneration,generation,authorizeAndVerify:async()=>true});
let env,app,db;
test.before(async()=>{
  env=await initializeTestEnvironment({projectId,firestore:{host:'127.0.0.1',port:Number(host.split(':')[1]),rules:fs.readFileSync(path.join(__dirname,'../../firestore.rules'),'utf8')}});
  await env.clearFirestore();
  app=initializeApp({projectId},'content-vnext-fixture');
  db=getFirestore(app);
});
test.after(async()=>{if(app)await deleteApp(app);if(env)await env.cleanup();});
test('real Firestore stage and server lookup enforce shared/private separation and default-deny client rules',async()=>{
  const a=scoped('private','alice','r1'),b=scoped('private','bob','r1');
  for(const x of [a,b,fixture])await publishCandidate(db,x,opts(0,1));
  const alice=env.authenticatedContext('alice').firestore(),bob=env.authenticatedContext('bob').firestore();
  for(const client of [alice,bob,env.unauthenticatedContext().firestore()]){
    await assertFails(getDoc(doc(client,'platformMaterials/fixture-lesson')));
    await assertFails(getDoc(doc(client,'users/alice/privateMaterials/fixture-lesson')));
    await assertFails(setDoc(doc(client,'platformMaterials/fixture-lesson'),{generation:9}));
    await assertFails(setDoc(doc(client,'users/alice/platformContentGrants/fixture-lesson'),{allowed:true,releaseId:'r1'}));
  }
  assert.equal((await lookupCandidate(db,{uid:'alice'},ref(a),'inflation')).postings.length,1);
  await assert.rejects(()=>lookupCandidate(db,{uid:'bob'},ref(a),'inflation'),/ACCESS_DENIED/);
  await assert.rejects(()=>lookupCandidate(db,{uid:'alice'},ref(fixture),'inflation'),/ACCESS_DENIED/);
  await db.doc('users/alice/platformContentGrants/fixture-lesson').set({allowed:true,releaseId:'r1'});
  assert.equal((await lookupCandidate(db,{uid:'alice'},ref(fixture),'inflation')).postings.length,1);
  await db.doc('users/alice/platformContentGrants/fixture-lesson').delete();
  await assert.rejects(()=>lookupCandidate(db,{uid:'alice'},ref(fixture),'inflation'),/ACCESS_DENIED/);
});
test('real Firestore competing release transactions and stale writer rejection',async()=>{
  const a=scoped('private','alice','r1'),b=scoped('private','alice','r2'),c=scoped('private','alice','r3');
  const result=await Promise.allSettled([publishCandidate(db,b,opts(1,2)),publishCandidate(db,c,opts(1,2))]);
  assert.equal(result.filter(x=>x.status==='fulfilled').length,1);
  const winner=result[0].status==='fulfilled'?b:c;
  await assert.rejects(()=>lookupCandidate(db,{uid:'alice'},ref(a),'inflation'),/NOT_CURRENT/);
  await removeCandidate(db,ref(winner),{expectedGeneration:2,generation:3,authorize:async()=>true});
  await assert.rejects(()=>publishCandidate(db,a,opts(0,1)),/STALE_GENERATION/);
});

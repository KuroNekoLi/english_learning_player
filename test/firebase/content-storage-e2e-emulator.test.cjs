'use strict';
const test=require('node:test'),assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const {createHash}=require('node:crypto');
const {initializeApp,deleteApp}=require('firebase-admin/app');
const {getFirestore}=require('firebase-admin/firestore');
const {getStorage}=require('firebase-admin/storage');
const {initializeTestEnvironment,assertFails}=require('@firebase/rules-unit-testing');
const {ref:storageRef,getBytes,uploadBytes}=require('firebase/storage');
const {createContentStorage}=require('../../firebase-functions/src/content/content-storage.cjs');
const {installFence}=require('../../firebase-functions/src/content/content-publication-fence.cjs');
const {publishFencedCandidate}=require('../../firebase-functions/src/content/content-vnext.cjs');
const {searchVocabulary}=require('../../firebase-functions/src/content/vocabulary-query.cjs');
const {resolveVocabularySegment}=require('../../firebase-functions/src/content/vocabulary-segment.cjs');
const projectId='demo-elp-content-vnext',bucketName=projectId+'.appspot.com';
for(const k of ['FIRESTORE_EMULATOR_HOST','FIREBASE_STORAGE_EMULATOR_HOST']){
 if(!/^127\.0\.0\.1:\d+$/.test(process.env[k]||'')||process.env.GCLOUD_PROJECT!==projectId)throw Error('DEMO_EMULATOR_REQUIRED');
}
const hash=v=>createHash('sha256').update(v).digest('hex');
const fixture=JSON.parse(fs.readFileSync(path.join(__dirname,'../fixtures/content-vnext/publisher-candidate.json'),'utf8'));
const transcript=Buffer.from("1\n00:00:01,000 --> 00:00:03,000\nInflation increases. Inflation.\n\u901a\u8ca8\u81a8\u8139\n\n2\n00:00:03,000 --> 00:00:05,000\nThe economy increased. Don't stop.\n\u7d93\u6fdf ABC\n");
let env,app,db,bucket,store;
test.before(async()=>{
 const [fh,fp]=process.env.FIRESTORE_EMULATOR_HOST.split(':'),[sh,sp]=process.env.FIREBASE_STORAGE_EMULATOR_HOST.split(':');
 env=await initializeTestEnvironment({projectId,firestore:{host:fh,port:Number(fp),rules:fs.readFileSync(path.join(__dirname,'../../firestore.rules'),'utf8')},storage:{host:sh,port:Number(sp),rules:fs.readFileSync(path.join(__dirname,'../../storage.rules'),'utf8')}});
 await env.clearFirestore();
 app=initializeApp({projectId,storageBucket:bucketName},'content-storage-fixture');
 db=getFirestore(app);bucket=getStorage(app).bucket();store=createContentStorage(bucket);
});
test.after(async()=>{if(app)await deleteApp(app);if(env)await env.cleanup();});
test('immutable staged Storage bytes to fenced Firestore release and original segment',async()=>{
 const m=JSON.parse(fixture.manifestJson);
 Object.assign(m,{scope:'private',ownerId:'alice',releaseId:'storage-r1',materialId:'storage-lesson'});
 m.artifacts=m.artifacts.filter(x=>['transcript','occurrence'].includes(x.kind));
 const manifestJson=JSON.stringify(m),bundle={...fixture,manifestJson,manifestSha256:hash(manifestJson)};
 const prefix='users/alice/contentArtifacts/storage-lesson/';
 const tr=prefix+hash(transcript),idx=prefix+fixture.indexSha256;
 const a=await store.stage(tr,transcript,'text/plain');
 const replay=await store.stage(tr,transcript,'text/plain');
 assert.deepEqual(a,replay);
 await store.stage(idx,Buffer.from(fixture.indexJson),'application/json');
 await assert.rejects(()=>store.stage(tr,Buffer.alloc(transcript.length),'text/plain'),/MISMATCH/);
 const wrong=prefix+hash('correct');
 await bucket.file(wrong).save(Buffer.from('invalid'));
 await assert.rejects(()=>store.stage(wrong,Buffer.from('correct'),'text/plain'),/MISMATCH/);
 assert.equal((await bucket.file(wrong).download())[0].toString(),'invalid');
 const client=env.authenticatedContext('alice').storage('gs://'+bucketName);
 await assertFails(getBytes(storageRef(client,tr)));
 await assertFails(uploadBytes(storageRef(client,tr),transcript));
 const fence={epoch:1,operationId:'storage-op',expectedGeneration:0,generation:1,expiresAtMs:Date.now()+600000,action:'publish',releaseId:m.releaseId,manifestSha256:bundle.manifestSha256};
 await installFence(db,m,fence);
 await publishFencedCandidate(db,bundle,{targetFence:fence,expectedGeneration:0,generation:1,authorize:async()=>true,loadArtifact:store.load});
 const result=await searchVocabulary(db,{uid:'alice'},{word:'inflation',scope:'private'});
 assert.equal(result.matches.length,1);
 const q=result.matches[0];
 const segment=await resolveVocabularySegment(db,{uid:'alice'},{content:q.content,transcriptSha256:q.transcriptSha256,segmentId:q.postings[0].segmentId},store.read);
 assert.equal(segment.english,'Inflation increases. Inflation.');
 assert.equal(segment.startMs,1000);
 await assert.rejects(()=>resolveVocabularySegment(db,{uid:'bob'},{content:q.content,transcriptSha256:q.transcriptSha256,segmentId:q.postings[0].segmentId},store.read),/ACCESS_DENIED/);
 if(process.env.ELP_TEST_CALLABLE_HTTP==='1'){
  const authHost=process.env.FIREBASE_AUTH_EMULATOR_HOST;
  assert.match(authHost,/^127\.0\.0\.1:\d+$/);
  const {getAuth}=require('firebase-admin/auth'),auth=getAuth(app);
  const pass='fixture-only-password';
  async function login(uid){
   const email=uid+'@fixture.invalid';
   await auth.createUser({uid,email,password:pass});
   const response=await fetch('http://'+authHost+'/identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=demo-key',
    {method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({email,password:pass,returnSecureToken:true})});
   assert.equal(response.status,200);
   return (await response.json()).idToken;
  }
  async function call(name,data,token){
   const r=await fetch('http://127.0.0.1:5002/'+projectId+'/us-central1/'+name,
    {method:'POST',headers:{'content-type':'application/json',...(token?{authorization:'Bearer '+token}:{})},body:JSON.stringify({data})});
   return {status:r.status,body:await r.json()};
  }
  const aliceToken=await login('alice'),bobToken=await login('bob');
  const found=await call('searchVocabularyVNext',{word:'inflation',scope:'private'},aliceToken);
  assert.equal(found.status,200,JSON.stringify(found.body));
  assert.equal(found.body.result.matches.length,1);
  const entry=found.body.result.matches[0];
  const data={content:entry.content,transcriptSha256:entry.transcriptSha256,segmentId:entry.postings[0].segmentId};
  const original=await call('readVocabularySegmentVNext',data,aliceToken);
  assert.equal(original.status,200,JSON.stringify(original.body));
  assert.equal(original.body.result.english,segment.english);
  assert.equal((await call('readVocabularySegmentVNext',data,bobToken)).status,403);
  assert.equal((await call('readVocabularySegmentVNext',data)).status,401);
  console.log('CALLABLE_HTTP_AUTH_STORAGE_PASS');
 }

});

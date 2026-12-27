'use strict';
const test=require('node:test'),assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const {createHash}=require('node:crypto');
const {initializeApp,deleteApp}=require('firebase-admin/app');
const {getFirestore}=require('firebase-admin/firestore');
const {initializeTestEnvironment,assertFails}=require('@firebase/rules-unit-testing');
const {doc,getDoc,setDoc}=require('firebase/firestore');
const {installFence,revokeFence}=require('../../firebase-functions/src/content/content-publication-fence.cjs');
const {publishFencedCandidate,removeFencedCandidate,lookupCandidate}=require('../../firebase-functions/src/content/content-vnext.cjs');
const projectId='demo-elp-content-vnext',host=process.env.FIRESTORE_EMULATOR_HOST;
if(!host||!/^127\.0\.0\.1:\d+$/.test(host)||process.env.GCLOUD_PROJECT!==projectId)throw Error('DEMO_FIRESTORE_EMULATOR_REQUIRED');
const hash=v=>createHash('sha256').update(v).digest('hex');
const fixture=JSON.parse(fs.readFileSync(path.join(__dirname,'../fixtures/content-vnext/publisher-candidate.json'),'utf8'));
const transcript=Buffer.from("1\n00:00:01,000 --> 00:00:03,000\nInflation increases. Inflation.\n\u901a\u8ca8\u81a8\u8139\n\n2\n00:00:03,000 --> 00:00:05,000\nThe economy increased. Don't stop.\n\u7d93\u6fdf ABC\n");
function candidate(releaseId){
 const m=JSON.parse(fixture.manifestJson);
 Object.assign(m,{scope:'private',ownerId:'alice',releaseId,materialId:'fenced-lesson'});
 m.artifacts=m.artifacts.filter(x=>['transcript','occurrence'].includes(x.kind));
 const manifestJson=JSON.stringify(m);
 return {...fixture,manifestJson,manifestSha256:hash(manifestJson)};
}
const ref=b=>JSON.parse(b.manifestJson);
const fence=(b,epoch,expectedGeneration,generation)=>({
 epoch,operationId:'operation-'+epoch,expectedGeneration,generation,expiresAtMs:Date.now()+600000,
 action:'publish',releaseId:ref(b).releaseId,manifestSha256:b.manifestSha256});
const load=async(path,length)=>{
 const bytes=[transcript,Buffer.from(fixture.indexJson)].find(b=>path==='users/alice/contentArtifacts/fenced-lesson/'+hash(b));
 assert.ok(bytes);assert.equal(bytes.length,length);
 return {generation:"1",stream:[bytes.subarray(0,3),bytes.subarray(3)]};
};
const opts=f=>({targetFence:f,expectedGeneration:f.expectedGeneration,generation:f.generation,authorize:async()=>true,loadArtifact:load});
let env,app,db;
test.before(async()=>{
 env=await initializeTestEnvironment({projectId,firestore:{host:'127.0.0.1',port:Number(host.split(':')[1]),rules:fs.readFileSync(path.join(__dirname,'../../firestore.rules'),'utf8')}});
 await env.clearFirestore();app=initializeApp({projectId},'content-fence-fixture');db=getFirestore(app);
});
test.after(async()=>{if(app)await deleteApp(app);if(env)await env.cleanup();});
test('fenced release needs target authority and exact artifact bytes',async()=>{
 const a=candidate('r1'),f=fence(a,1,0,1),r=ref(a);
 await assert.rejects(()=>publishFencedCandidate(db,a,{...opts(f),targetFence:undefined}),/FENCE_REJECTED/);
 await assert.rejects(()=>publishFencedCandidate(db,a,opts(f)),/FENCE_REJECTED/);
 await installFence(db,r,f);
 await assert.rejects(()=>publishFencedCandidate(db,a,{...opts(f),loadArtifact:async(_,n)=>({generation:"1",stream:[Buffer.alloc(n)]})}),/ARTIFACT_MISMATCH/);
 assert.equal((await db.doc('users/alice/privateMaterials/fenced-lesson').get()).exists,false);
 await publishFencedCandidate(db,a,opts(f));
 await publishFencedCandidate(db,a,opts(f));
 await assert.rejects(()=>publishFencedCandidate(db,a,{...opts(f),loadArtifact:async(p,n)=>({...await load(p,n),generation:'2'})}),/ARTIFACT_GENERATION_CHANGED/);
 await assert.rejects(()=>publishFencedCandidate(db,a,{...opts(f),loadArtifact:async(p,n)=>(await load(p,n)).stream}),/GENERATION_REQUIRED/);

 assert.equal((await lookupCandidate(db,{uid:'alice'},r,'inflation')).postings.length,1);
 const client=env.authenticatedContext('alice').firestore();
 await assertFails(getDoc(doc(client,'users/alice/privateMaterials/fenced-lesson/publicationControl/fence')));
 await assertFails(setDoc(doc(client,'users/alice/privateMaterials/fenced-lesson/publicationControl/fence'),{epoch:999,active:true}));
});
test('revocation immediately before final CAS blocks stale publisher and replay',async()=>{
 const a=candidate('r1'),b=candidate('r2'),f=fence(b,2,1,2);
 await installFence(db,ref(b),f);
 let calls=0;
 await assert.rejects(()=>publishFencedCandidate(db,b,{...opts(f),authorize:async()=>{
   if(++calls===3)await revokeFence(db,ref(b),f.epoch);
   return true;
 }}),/FENCE_REJECTED/);
 assert.equal(calls,3);
 assert.equal((await lookupCandidate(db,{uid:'alice'},ref(a),'inflation')).postings.length,1);
 await assert.rejects(()=>lookupCandidate(db,{uid:'alice'},ref(b),'inflation'),/NOT_CURRENT/);
 await assert.rejects(()=>installFence(db,ref(b),f),/FENCE_REJECTED/);
 const next=fence(b,3,1,2);
 await installFence(db,ref(b),next);
 await publishFencedCandidate(db,b,opts(next));
 await assert.rejects(()=>publishFencedCandidate(db,b,opts(f)),/FENCE_REJECTED/);
});
test('expired and superseded fences reject activation; removal fenced as well',async()=>{
 const b=candidate('r2'),c=candidate('r3'),r=ref(c);
 const expired={...fence(c,4,2,3),expiresAtMs:1};
 await installFence(db,r,expired);
 await assert.rejects(()=>publishFencedCandidate(db,c,opts(expired)),/FENCE_REJECTED/);
 const remove={...fence(c,5,2,3),action:'remove',releaseId:null,manifestSha256:null};
 await installFence(db,r,remove);
 await assert.rejects(()=>removeFencedCandidate(db,r,{...opts(remove),targetFence:{...remove,operationId:'other'}}),/FENCE_REJECTED/);
 await removeFencedCandidate(db,r,opts(remove));
 await assert.rejects(()=>lookupCandidate(db,{uid:'alice'},ref(b),'inflation'),/NOT_CURRENT/);
 await assert.rejects(()=>installFence(db,r,expired),/FENCE_REJECTED/);
});

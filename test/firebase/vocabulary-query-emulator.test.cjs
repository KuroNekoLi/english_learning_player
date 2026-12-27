'use strict';
const test=require('node:test'),assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const {createHash}=require('node:crypto');
const {initializeApp,deleteApp}=require('firebase-admin/app');
const {getFirestore}=require('firebase-admin/firestore');
const {initializeTestEnvironment,assertFails}=require('@firebase/rules-unit-testing');
const {doc,setDoc,getDoc}=require('firebase/firestore');
const {publishCandidate,removeCandidate}=require('../../firebase-functions/src/content/content-vnext.cjs');
const {searchVocabulary,PAGE_BUDGET}=require('../../firebase-functions/src/content/vocabulary-query.cjs');
const projectId='demo-elp-content-vnext',host=process.env.FIRESTORE_EMULATOR_HOST;
if(!host||!/^127\.0\.0\.1:\d+$/.test(host)||process.env.GCLOUD_PROJECT!==projectId)throw Error('DEMO_FIRESTORE_EMULATOR_REQUIRED');
const fixture=JSON.parse(fs.readFileSync(path.join(__dirname,'../fixtures/content-vnext/publisher-candidate.json'),'utf8'));
const hash=v=>createHash('sha256').update(v).digest('hex');
function candidate(scope,ownerId,materialId,releaseId='r1'){
 const m=JSON.parse(fixture.manifestJson),idx=JSON.parse(fixture.indexJson);
 Object.assign(m,{scope,ownerId,materialId,releaseId,title:'Fixture '+materialId});
 idx.postings=[{lemma:'auditword',segmentId:'cue-1',startMs:100,endMs:200}];
 const indexJson=JSON.stringify(idx),indexSha256=hash(indexJson);
 Object.assign(m.artifacts.find(a=>a.kind==='occurrence'),{sha256:indexSha256,byteLength:Buffer.byteLength(indexJson)});
 const manifestJson=JSON.stringify(m);
 return {manifestJson,manifestSha256:hash(manifestJson),indexJson,indexSha256};
}
const ref=b=>JSON.parse(b.manifestJson),opts=(expectedGeneration,generation)=>({expectedGeneration,generation,authorizeAndVerify:async()=>true});
const alice={uid:'alice'},bob={uid:'bob'};
const query=(scope,cursor)=>({word:'auditword',scope,...(cursor?{cursor}:{})});
let app,db,env;
test.before(async()=>{
 env=await initializeTestEnvironment({projectId,firestore:{host:'127.0.0.1',port:Number(host.split(':')[1]),rules:fs.readFileSync(path.join(__dirname,'../../firestore.rules'),'utf8')}});
 await env.clearFirestore();app=initializeApp({projectId},'vocabulary-query-fixture');db=getFirestore(app);
});
test.after(async()=>{if(app)await deleteApp(app);if(env)await env.cleanup();});
test('one scoped indexed query, 1000 unrelated postings, no private cross-account disclosure',async()=>{
 const a=candidate('private','alice','lesson'),b=candidate('private','bob','lesson');
 await publishCandidate(db,a,opts(0,1));await publishCandidate(db,b,opts(0,1));
 for(let from=0;from<1000;from+=250){
  const batch=db.batch();
  for(let i=from;i<from+250;i++){
   // Deliberately unrelated metadata-only fixture rows: must not be fetched/decoded.
   batch.set(db.doc('users/alice/privateMaterials/irrelevant-'+i+'/releases/r1/occurrencePages/fixture'),
     {searchScope:'private:alice',lemma:'irrelevant',sortKey:hash(String(i))+'-0000'});
  }
  await batch.commit();
 }
 const result=await searchVocabulary(db,alice,query('private'));
 assert.equal(result.matches.length,1);assert.equal(result.matches[0].content.ownerId,'alice');
 assert.equal(result.readPositions,2);assert.equal(result.nextCursor,null);
 assert.equal((await searchVocabulary(db,bob,query('private'))).matches[0].content.ownerId,'bob');
 await assert.rejects(()=>searchVocabulary(db,null,query('private')),/ACCESS_DENIED/);
 await assert.rejects(()=>searchVocabulary(db,{uid:'reader',token:{elpReadOnlyOwnerUid:'alice'}},query('private')),/ACCESS_DENIED/);
 await assert.rejects(()=>searchVocabulary(db,bob,{...query('private'),ownerId:'alice'}),/QUERY_INVALID/);
});
test('platform grant, paginated candidates, stale and revoked releases, default-deny grants',async()=>{
 for(let i=0;i<9;i++)await publishCandidate(db,candidate('platform',null,'shared-'+i),opts(0,1));
 await assert.rejects(()=>searchVocabulary(db,alice,query('platform')),/ACCESS_DENIED/);
 const client=env.authenticatedContext('alice').firestore();
 await assertFails(setDoc(doc(client,'users/alice/platformSearchAccess/state'),{allowed:true}));
 await assertFails(getDoc(doc(client,'users/alice/platformSearchAccess/state')));
 await db.doc('users/alice/platformSearchAccess/state').set({allowed:true});
 for(let i=0;i<9;i++)await db.doc('users/alice/platformContentGrants/shared-'+i).set({allowed:i!==4,releaseId:'r1'});
 const old=candidate('platform',null,'shared-0');
 await publishCandidate(db,candidate('platform',null,'shared-0','r2'),opts(1,2));
 await removeCandidate(db,ref(candidate('platform',null,'shared-1')),{expectedGeneration:1,generation:2,authorize:async()=>true});
 const ids=[];let cursor=null,requests=0;
 do{
  const result=await searchVocabulary(db,alice,query('platform',cursor));
  assert.ok(result.readPositions<=1+PAGE_BUDGET*3);
  for(const m of result.matches)ids.push(m.content.materialId);
  cursor=result.nextCursor;assert.ok(++requests<5);
 }while(cursor!==null);
 assert.deepEqual(ids.sort(),['shared-2','shared-3','shared-5','shared-6','shared-7','shared-8']);
 assert.equal(requests,2);
 await db.doc('users/alice/platformSearchAccess/state').delete();
 await assert.rejects(()=>searchVocabulary(db,alice,query('platform')),/ACCESS_DENIED/);
});

test('segment resolves source bytes and rechecks permission after I/O',async()=>{
 const {resolveVocabularySegment}=require('../../firebase-functions/src/content/vocabulary-segment.cjs');
 const bytes=Buffer.from("1\n00:00:01,000 --> 00:00:03,000\nInflation increases. Inflation.\n\u901a\u8ca8\u81a8\u8139\n\n2\n00:00:03,000 --> 00:00:05,000\nThe economy increased. Don't stop.\n\u7d93\u6fdf ABC\n");
 const r=ref(fixture),sha=hash(bytes);
 assert.equal(sha,JSON.parse(fixture.indexJson).transcriptSha256);
 await publishCandidate(db,fixture,opts(0,1));
 await db.doc('users/alice/platformSearchAccess/state').set({allowed:true});
 const grant=db.doc('users/alice/platformContentGrants/'+r.materialId);
 await grant.set({allowed:true,releaseId:r.releaseId});
 const data={content:{scope:r.scope,ownerId:r.ownerId,materialId:r.materialId,releaseId:r.releaseId},transcriptSha256:sha,segmentId:'cue-1'};
 let loads=0;
 const load=async(path,length)=>{loads++;assert.equal(path,'platform-content/'+r.materialId+'/artifacts/'+sha);assert.equal(length,bytes.length);return bytes;};
 const segment=await resolveVocabularySegment(db,alice,data,load);
 assert.equal(segment.english,'Inflation increases. Inflation.');
 assert.equal(segment.startMs,1000);assert.equal(segment.endMs,3000);
 assert.equal(loads,1);
 await assert.rejects(()=>resolveVocabularySegment(db,bob,data,load),/ACCESS_DENIED/);
 assert.equal(loads,1);
 await assert.rejects(()=>resolveVocabularySegment(db,alice,data,async()=>Buffer.alloc(bytes.length)),/ARTIFACT_MISMATCH/);
 await assert.rejects(()=>resolveVocabularySegment(db,alice,data,async()=>{await grant.delete();return bytes;}),/ACCESS_DENIED/);
});

'use strict';
const test=require('node:test'),assert=require('node:assert/strict'),fs=require('node:fs');
const {createHash}=require('node:crypto');
const {verifyBundle,publishCandidate,removeCandidate,lookupCandidate}=require('../../firebase-functions/src/content/content-vnext.cjs');
const original=JSON.parse(fs.readFileSync(require('node:path').join(__dirname,'../fixtures/content-vnext/publisher-candidate.json'),'utf8'));
const hash=v=>createHash('sha256').update(v).digest('hex');
function bundle(scope,ownerId,releaseId,postings){
  const m=JSON.parse(original.manifestJson),idx=JSON.parse(original.indexJson);
  Object.assign(m,{scope,ownerId,releaseId});
  if(postings)idx.postings=postings;
  const indexJson=JSON.stringify(idx),indexSha256=hash(indexJson);
  Object.assign(m.artifacts.find(x=>x.kind==='occurrence'),{sha256:indexSha256,byteLength:Buffer.byteLength(indexJson)});
  const manifestJson=JSON.stringify(m);
  return {manifestJson,manifestSha256:hash(manifestJson),indexJson,indexSha256};
}
const ref=b=>JSON.parse(b.manifestJson);
// Serial in-memory Firestore-shaped transaction double. Not the emulator.
function memoryDb(){
  const db={rows:new Map(),failure:null,tail:Promise.resolve(),doc(path){
    return {path,collection(name){return {doc(id){return db.doc(path+'/'+name+'/'+id)}}}};
  },runTransaction(action){
    const run=async()=>{
      const draft=new Map(db.rows),snapshot=r=>({exists:draft.has(r.path),data:()=>structuredClone(draft.get(r.path))});
      const tx={get:async r=>snapshot(r),getAll:async(...refs)=>refs.map(snapshot),
        create(r,v){if(db.failure?.(r.path))throw Error('INJECTED_STAGE_FAILURE');if(draft.has(r.path))throw Error('ALREADY_EXISTS');draft.set(r.path,structuredClone(v));},
        set(r,v){draft.set(r.path,structuredClone(v));}};
      const result=await action(tx);db.rows=draft;return result;
    };
    const next=db.tail.then(run);db.tail=next.catch(()=>{});return next;
  }};
  return db;
}
const options=(expectedGeneration,generation)=>({expectedGeneration,generation,authorizeAndVerify:async()=>true});
function grant(db,uid,r){db.rows.set('users/'+uid+'/platformContentGrants/'+r.materialId,{allowed:true,releaseId:r.releaseId});}
test('TypeScript bundle accepted; tampering rejected',()=>{
  assert.ok(verifyBundle(original).terms.has('inflation'));
  assert.throws(()=>verifyBundle({...original,indexJson:original.indexJson+' '}),/DIGEST/);
  const m=JSON.parse(original.manifestJson);delete m.materialId;
  const manifestJson=JSON.stringify(m);
  assert.throws(()=>verifyBundle({...original,manifestJson,manifestSha256:hash(manifestJson)}),/MANIFEST_INVALID/);
});
test('server scope isolation, explicit platform grant, denial and revocation',async()=>{
  const db=memoryDb(),a=bundle('private','alice','r1'),b=bundle('private','bob','r1');
  for(const candidate of [a,b,original])await publishCandidate(db,candidate,options(0,1));
  await assert.rejects(()=>lookupCandidate(db,{uid:'bob'},ref(a),'inflation'),/ACCESS_DENIED/);
  await assert.rejects(()=>lookupCandidate(db,null,ref(a),'inflation'),/ACCESS_DENIED/);
  await assert.rejects(()=>lookupCandidate(db,{uid:'reader',token:{elpReadOnlyOwnerUid:'alice'}},ref(a),'inflation'),/ACCESS_DENIED/);
  assert.equal((await lookupCandidate(db,{uid:'alice'},ref(a),'inflation')).postings.length,1);
  await assert.rejects(()=>lookupCandidate(db,{uid:'alice'},ref(original),'inflation'),/ACCESS_DENIED/);
  grant(db,'alice',ref(original));
  assert.equal((await lookupCandidate(db,{uid:'alice'},ref(original),'inflation')).postings.length,1);
  db.rows.delete('users/alice/platformContentGrants/'+ref(original).materialId);
  await assert.rejects(()=>lookupCandidate(db,{uid:'alice'},ref(original),'inflation'),/ACCESS_DENIED/);
});
test('stage failure and lost authority leave old pointer; retry idempotent',async()=>{
  const db=memoryDb(),a=bundle('private','alice','r1'),b=bundle('private','alice','r2');
  await publishCandidate(db,a,options(0,1));
  db.failure=path=>path.includes('/releases/r2/occurrencePages/');
  await assert.rejects(()=>publishCandidate(db,b,options(1,2)),/INJECTED_STAGE_FAILURE/);
  assert.equal((await lookupCandidate(db,{uid:'alice'},ref(a),'inflation')).postings.length,1);
  await assert.rejects(()=>lookupCandidate(db,{uid:'alice'},ref(b),'inflation'),/NOT_CURRENT/);
  db.failure=null;let checks=0;
  await assert.rejects(()=>publishCandidate(db,b,{...options(1,2),authorizeAndVerify:async()=>++checks===1}),/PUBLICATION_DENIED/);
  await publishCandidate(db,b,options(1,2));
  await publishCandidate(db,b,options(1,2));
  await assert.rejects(()=>lookupCandidate(db,{uid:'alice'},ref(a),'inflation'),/NOT_CURRENT/);
  const changed=bundle('private','alice','r2',[]);
  await assert.rejects(()=>publishCandidate(db,changed,options(2,3)),/RELEASE_IMMUTABLE/);
});
test('concurrent releases, tombstone and stale generation',async()=>{
  const db=memoryDb(),a=bundle('private','alice','r1'),b=bundle('private','alice','r2'),c=bundle('private','alice','r3');
  await publishCandidate(db,a,options(0,1));
  const results=await Promise.allSettled([publishCandidate(db,b,options(1,2)),publishCandidate(db,c,options(1,2))]);
  assert.equal(results.filter(x=>x.status==='fulfilled').length,1);
  const winner=results[0].status==='fulfilled'?b:c;
  await removeCandidate(db,ref(winner),{expectedGeneration:2,generation:3,authorize:async()=>true});
  await assert.rejects(()=>lookupCandidate(db,{uid:'alice'},ref(winner),'inflation'),/NOT_CURRENT/);
  await assert.rejects(()=>publishCandidate(db,a,options(0,1)),/STALE_GENERATION/);
});
test('bounded pages and large staging across transaction batches',async()=>{
  const db=memoryDb(),postings=Array.from({length:123},(_,i)=>({lemma:'inflation',segmentId:'cue-'+i,startMs:i,endMs:i+1}));
  for(let i=0;i<90;i++)postings.push({lemma:'word'+String.fromCharCode(97+Math.floor(i/26),97+i%26),segmentId:'cue-1',startMs:0,endMs:1});
  const b=bundle('private','alice','r1',postings);
  const r=await publishCandidate(db,b,options(0,1));assert.equal(r.pageCount,93);
  const a=await lookupCandidate(db,{uid:'alice'},ref(b),'inflation');
  const c=await lookupCandidate(db,{uid:'alice'},ref(b),'inflation',{page:a.nextPage});
  const d=await lookupCandidate(db,{uid:'alice'},ref(b),'inflation',{page:c.nextPage});
  assert.deepEqual([a.postings.length,c.postings.length,d.postings.length],[50,50,23]);
  assert.equal(d.nextPage,null);
  await assert.rejects(()=>lookupCandidate(db,{uid:'alice'},ref(b),'inflation',{page:9999}),/QUERY_INVALID/);
});

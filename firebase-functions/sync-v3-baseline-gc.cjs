'use strict';
const {domainPaths,validateDomainState,MAX_ATTEMPTS}=require('./sync-v3-domain.cjs');
const {wordBaselineRef,validateWordBaseline}=require('./sync-v3-retention.cjs');
const {chunkId}=require('./word-bank-snapshot.cjs');
const STAGING_GRACE_MS=24*60*60*1000,RETIRED_GRACE_MS=7*STAGING_GRACE_MS;
const ID=/^[a-f0-9]{32}$/,MAX_CHUNKS=10000,CHUNK_PAGE=10,MAX_BUILDS=5;
const markerPath=(paths,id)=>{
  if(typeof id!=='string'||!ID.test(id))throw new TypeError('Invalid baseline ID.');
  return paths.state+'/baselineBuilds/'+id;
};
function buildMarker(uid,manifest,now){
  return {protocolVersion:3,ownerId:uid,baselineId:manifest.generation,syncGeneration:manifest.syncGeneration,
    revision:manifest.revision,chunkCount:manifest.chunkCount,digest:manifest.digest,status:'STAGING',
    dueAtMs:now+STAGING_GRACE_MS,nextIndex:0};
}
function validateMarker(v,uid,id){
  if(!v||v.protocolVersion!==3||v.ownerId!==uid||v.baselineId!==id||!ID.test(id)||
    !Number.isSafeInteger(v.syncGeneration)||v.syncGeneration<1||!Number.isSafeInteger(v.revision)||v.revision<0||
    !Number.isSafeInteger(v.chunkCount)||v.chunkCount<0||v.chunkCount>MAX_CHUNKS||
    !Number.isSafeInteger(v.nextIndex)||v.nextIndex<0||v.nextIndex>v.chunkCount||
    !/^[a-f0-9]{64}$/.test(v.digest)||!['STAGING','ACTIVE','RETIRED','DELETING','DELETED'].includes(v.status)||
    (['STAGING','RETIRED','DELETING'].includes(v.status)&&!Number.isSafeInteger(v.dueAtMs)))throw new Error('Invalid baseline lifecycle marker.');
  return v;
}
function matchesManifest(v,m){
  return m?.protocolVersion===3&&m.ownerId===v.ownerId&&m.generation===v.baselineId&&m.syncGeneration===v.syncGeneration&&
    m.revision===v.revision&&m.chunkCount===v.chunkCount&&m.digest===v.digest;
}
async function collectWordBaselines({db,FieldValue,uid,mode='preview',nowMs=Date.now(),limit=MAX_BUILDS}){
  if(!['off','preview','apply'].includes(mode)||!Number.isSafeInteger(nowMs)||nowMs<1||
    !Number.isInteger(limit)||limit<1||limit>MAX_BUILDS)throw new TypeError('Invalid baseline GC options.');
  if(mode==='off')return {status:'off',deletedChunks:0,deletedBaselines:0};
  const paths=domainPaths(uid,'wordBank'),sr=db.doc(paths.state);
  const page=await db.collection(paths.state+'/baselineBuilds').where('dueAtMs','<=',nowMs).orderBy('dueAtMs').limit(limit).get();
  const results=[];
  for(const d of page.docs){
    const result=await db.runTransaction(async tx=>{
      const [sd,md]=await Promise.all([tx.get(sr),tx.get(d.ref)]);
      if(!md.exists)return {status:'missing',deletedChunks:0};
      const state=validateDomainState(sd.data(),'wordBank'),v=validateMarker(md.data(),uid,d.id);
      if(!state.ready||v.baselineId===state.baselineId||!['STAGING','RETIRED','DELETING'].includes(v.status)||v.dueAtMs>nowMs)
        return {status:'protected',deletedChunks:0};
      // Only tracked builds are eligible; never enumerate or delete unknown
      // subcollections. Check current baseline existence before deleting anything.
      const active=await tx.get(db.doc(wordBaselineRef(paths,state)));
      validateWordBaseline(active.data(),uid,state);
      const base=paths.state+'/baselines/'+v.baselineId,manifestRef=db.doc(base),manifest=await tx.get(manifestRef);
      if(manifest.exists&&!matchesManifest(v,manifest.data()))throw new Error('Baseline GC manifest mismatch.');
      if(v.status==='STAGING'&&manifest.exists)throw new Error('Unactivated staging marker has manifest.');
      if(v.status==='RETIRED'&&!manifest.exists)throw new Error('Retired manifest missing.');
      const end=Math.min(v.chunkCount,v.nextIndex+CHUNK_PAGE),refs=[];
      for(let i=v.nextIndex;i<end;i++)refs.push(db.doc(base+'/chunks/'+chunkId(v.baselineId,i)));
      const docs=await Promise.all(refs.map(ref=>tx.get(ref)));
      for(const [j,chunk] of docs.entries()){
        if(!chunk.exists)continue;
        const c=chunk.data();
        if(c.protocolVersion!==3||c.ownerId!==uid||c.generation!==v.baselineId||c.syncGeneration!==v.syncGeneration||
          c.revision!==v.revision||c.index!==v.nextIndex+j)throw new Error('Baseline GC chunk mismatch.');
      }
      const count=docs.filter(d=>d.exists).length,complete=end===v.chunkCount;
      if(mode==='preview')return {status:'preview',candidateChunks:count,complete,deletedChunks:0};
      for(const chunk of docs)if(chunk.exists)tx.delete(chunk.ref);
      if(complete&&manifest.exists)tx.delete(manifestRef);
      tx.update(md.ref,{nextIndex:end,status:complete?'DELETED':'DELETING',
        dueAtMs:complete?FieldValue.delete():nowMs,updatedAt:FieldValue.serverTimestamp()});
      return {status:complete?'deleted':'partial',deletedChunks:count,deletedBaselines:complete?1:0};
    },mode==='preview'?{readOnly:true}:{maxAttempts:MAX_ATTEMPTS});
    results.push(result);
  }
  return {status:mode,deletedChunks:results.reduce((n,r)=>n+r.deletedChunks,0),
    deletedBaselines:results.reduce((n,r)=>n+(r.deletedBaselines??0),0),results};
}
module.exports={STAGING_GRACE_MS,RETIRED_GRACE_MS,markerPath,buildMarker,validateMarker,matchesManifest,collectWordBaselines};

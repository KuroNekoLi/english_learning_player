'use strict';
const {domainPaths,validateDomainState,MAX_ATTEMPTS}=require('./sync-v3-domain.cjs');
const {assertPartition,partitionPath}=require('./sync-v3-catalog-partitions.cjs');
const {validateProgressSnapshot}=require('./progress-snapshot.cjs');
const RETENTION_DAYS=30,MIN_TAIL=100,BATCH_SIZE=200;
function wordBaselineRef(paths,state){
  if(typeof state.baselineId!=='string'||!/^[a-f0-9]{32}$/.test(state.baselineId)||
    !Number.isSafeInteger(state.baselineRevision)||state.baselineRevision<state.retentionFloor||state.baselineRevision>state.revision)
    throw new Error('Invalid word baseline pointer.');
  return paths.state+'/baselines/'+state.baselineId;
}
function validateWordBaseline(v,uid,state){
  if(!v||v.protocolVersion!==3||v.schemaVersion!==1||v.ownerId!==uid||v.syncGeneration!==state.generation||
    v.generation!==state.baselineId||v.revision!==state.baselineRevision||
    !Number.isSafeInteger(v.chunkCount)||v.chunkCount<0||v.chunkCount>10000||
    !Number.isSafeInteger(v.entryCount)||v.entryCount<0||(v.entryCount===0)!==(v.chunkCount===0)||
    typeof v.digest!=='string'||!/^[a-f0-9]{64}$/.test(v.digest))throw new Error('Invalid word baseline manifest.');
  return v;
}
function validateEvent(doc,paths,state,sequence){
  const v=doc.data();
  if(!v||doc.id!==paths.event(state.generation,sequence).split('/').at(-1)||
    v.protocolVersion!==3||v.domain!==state.domain||v.generation!==state.generation||v.sequence!==sequence||
    !['upsert','delete'].includes(v.operation)||typeof v.entityScope!=='string'||typeof v.entityId!=='string'||
    !Number.isFinite(v.createdAt?.toMillis?.()))throw new Error('Invalid V3 event or sequence gap.');
  return v;
}
async function retainDomain({db,FieldValue,uid,domain,mode='preview',nowMs=Date.now()}){
  if(!['off','preview','apply'].includes(mode)||!Number.isSafeInteger(nowMs)||nowMs<1)throw new TypeError('Invalid retention request.');
  if(mode==='off')return {status:'off'};
  const paths=domainPaths(uid,domain),ref=db.doc(paths.state);
  return db.runTransaction(async tx=>{
    const state=validateDomainState((await tx.get(ref)).data(),domain);
    if(!state.ready)throw new Error('Domain not ready.');
    let coverage=state.revision;
    if(domain==='catalog'){
      const count=state.partitionCount;
      if(![1,2,4,8,16,32,64].includes(count))throw new Error('Invalid partitions.');
      const parts=await Promise.all(Array.from({length:count},(_,i)=>tx.get(db.doc(partitionPath(uid,state.generation,i,count)))));
      let maximum=0;
      for(const [i,d] of parts.entries()){
        const v=d.data();assertPartition(uid,v,{generation:state.generation,count,revision:state.revision});
        if(v.index!==i)throw new Error('Partition index mismatch.');
        maximum=Math.max(maximum,v.snapshot.highWater);
      }
      if(maximum!==state.revision)throw new Error('Catalog baseline does not cover current revision.');
    }else if(domain==='progress'){
      const v=validateProgressSnapshot((await tx.get(db.doc(paths.snapshot(state.snapshotGeneration)))).data());
      if(v.epoch!==state.generation||v.highWater!==state.revision)throw new Error('Progress snapshot mismatch.');
    }else{
      const manifest=validateWordBaseline((await tx.get(db.doc(wordBaselineRef(paths,state)))).data(),uid,state);
      coverage=manifest.revision;
    }
    const end=Math.min(state.revision-MIN_TAIL,coverage,state.retentionFloor+BATCH_SIZE);
    const result={status:'no_candidates',domain,generation:state.generation,retentionFloor:state.retentionFloor,candidateCount:0,deletedCount:0};
    if(end<=state.retentionFloor)return result;
    const first=state.retentionFloor+1;
    const page=await tx.get(db.collection(paths.state+'/events').orderBy('__name__')
      .startAt(paths.event(state.generation,first).split('/').at(-1))
      .endAt(paths.event(state.generation,end).split('/').at(-1)).limit(end-first+1));
    if(page.size!==end-first+1)throw new Error('Retention event gap.');
    const valid=page.docs.map((d,i)=>({doc:d,event:validateEvent(d,paths,state,first+i)})),candidates=[];
    for(const v of valid){
      if(v.event.createdAt.toMillis()>=nowMs-RETENTION_DAYS*86400000)break;
      candidates.push(v);
    }
    result.candidateCount=candidates.length;
    if(!candidates.length)return result;
    if(mode==='preview')return {...result,status:'preview'};
    const floor=candidates.at(-1).event.sequence;
    for(const {doc} of candidates)tx.delete(doc.ref);
    tx.update(ref,{retentionFloor:floor,retentionUpdatedAt:FieldValue.serverTimestamp()});
    return {...result,status:'applied',retentionFloor:floor,deletedCount:candidates.length};
  },mode==='preview'?{readOnly:true}:{maxAttempts:MAX_ATTEMPTS});
}
module.exports={RETENTION_DAYS,MIN_TAIL,BATCH_SIZE,wordBaselineRef,validateWordBaseline,validateEvent,retainDomain};

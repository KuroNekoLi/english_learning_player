'use strict';
const {createHash}=require('node:crypto');
const {isDeepStrictEqual}=require('node:util');
const {domainPaths,validateDomainState,runDomainProjection}=require('../../../firebase-functions/src/sync_v3/domain.cjs');
const {validateProgressSnapshot,applyProgressSnapshot}=require('../../../firebase-functions/src/sync_v3/schemas/progress-snapshot.cjs');
const stable=v=>Array.isArray(v)?v.map(stable):v&&typeof v==='object'?Object.fromEntries(Object.keys(v).sort().map(k=>[k,stable(v[k])])):v;
const hash=v=>createHash('sha256').update(JSON.stringify(stable(v))).digest('hex');
async function reconcileProgressV3({db,FieldValue,uid,materialIds,expectedPlanHash,logger=console}){
  if(!Array.isArray(materialIds)||!materialIds.length||materialIds.length>80||
    materialIds.some(id=>typeof id!=='string'||!/^[A-Za-z0-9_-]{1,128}$/.test(id)))throw new TypeError('Invalid reconciliation scope.');
  const ids=[...new Set(materialIds)].sort(),paths=domainPaths(uid,'progress');
  const plan=async(read,state)=>{
    if(!state.ready)throw new Error('Progress not ready.');
    const path=paths.snapshot(state.snapshotGeneration),snap=validateProgressSnapshot((await read(path)).data());
    if(snap.epoch!==state.generation||snap.highWater!==state.revision)throw new Error('Progress snapshot mismatch.');
    const changes=[],basis=[];
    for(const id of ids){
      const d=await read('users/'+uid+'/progress/'+id),v=d.exists?d.data():null;
      if(v&&(!Number.isSafeInteger(v.revision)||v.revision<1||v.checkpoint?.ownerId!==uid||v.checkpoint?.materialId!==id))throw new Error('Invalid canonical progress.');
      const prior=snap.entries.find(e=>e.materialId===id)??null;
      const entry=v?{materialId:id,revision:v.revision,checkpoint:v.checkpoint}:null;
      basis.push({id,prior,entry});
      if(!isDeepStrictEqual(prior,entry))changes.push({materialId:id,kind:!prior?'missing':!entry?'projection_only':'divergent',entry});
    }
    return {planHash:hash({uid,generation:state.generation,revision:state.revision,basis}),changes,snap,path};
  };
  if(expectedPlanHash===undefined){
    return db.runTransaction(async tx=>{
      const read=path=>tx.get(db.doc(path)),state=validateDomainState((await read(paths.state)).data(),'progress');
      const p=await plan(read,state);
      return {planHash:p.planHash,changes:p.changes.map(({materialId,kind})=>({materialId,kind}))};
    },{readOnly:true});
  }
  if(typeof expectedPlanHash!=='string'||!/^[a-f0-9]{64}$/.test(expectedPlanHash))throw new TypeError('Invalid reviewed plan hash.');
  return runDomainProjection({db,FieldValue,uid,domain:'progress',eventId:'reconcile:'+expectedPlanHash,operation:'reconcile',logger,
    prepare:async({read,state})=>{
      const p=await plan(read,state);
      if(p.planHash!==expectedPlanHash)throw new Error('Reconciliation plan changed.');
      let next=p.snap;
      const events=[];
      for(const {materialId,entry} of p.changes){
        const operation=entry?'upsert':'delete';
        next=applyProgressSnapshot(next,materialId,operation,entry,{authoritative:true});
        events.push({entityScope:'progress',entityId:materialId,operation,payload:entry??{materialId}});
      }
      const revision=state.revision+events.length;
      return {events,snapshots:events.length?[{path:p.path,data:{...next,revision,highWater:revision}}]:[]};
    }});
}
module.exports={reconcileProgressV3};

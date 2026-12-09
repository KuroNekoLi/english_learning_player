'use strict';
const {isDeepStrictEqual}=require('node:util');
const {validateProgressSnapshot,applyProgressSnapshot}=require('./progress-snapshot.cjs');
const {runDomainProjection}=require('./sync-v3-domain.cjs');
function createV3ProgressProjector({db,FieldValue,logger=console}){
  return async (event,sourceRecoveryToken)=>{
    const {uid,materialId}=event.params??{};
    if(typeof materialId!=='string'||!/^[A-Za-z0-9_-]{1,128}$/.test(materialId))throw new TypeError('Invalid progress identity.');
    return runDomainProjection({db,FieldValue,uid,domain:'progress',eventId:event.id,operation:'project_progress',logger,sourceRecoveryToken,
      prepare:async({read,state,paths})=>{
        const path=paths.snapshot(state.snapshotGeneration);
        const [snap,source]=await Promise.all([read(path),read('users/'+uid+'/progress/'+materialId)]);
        const current=validateProgressSnapshot(snap.data());
        if(current.epoch!==state.generation||current.highWater!==state.revision)throw new Error('Progress snapshot mismatch.');
        const canonical=source.exists?source.data():null;
        if(canonical&&(!Number.isSafeInteger(canonical.revision)||canonical.revision<1||
          canonical.checkpoint?.materialId!==materialId||canonical.checkpoint?.ownerId!==uid))throw new TypeError('Invalid progress source.');
        const prior=current.entries.find(e=>e.materialId===materialId)??null;
        const entry=canonical?{materialId,revision:canonical.revision,checkpoint:canonical.checkpoint}:null;
        if(isDeepStrictEqual(prior,entry))return {};
        const operation=entry?'upsert':'delete',sequence=state.revision+1;
        const next=applyProgressSnapshot(current,materialId,operation,canonical,{authoritative:true});
        return {events:[{entityScope:'progress',entityId:materialId,operation,payload:entry??{materialId}}],
          snapshots:[{path,data:{...next,revision:sequence,highWater:sequence}}]};
      }});
  };
}
module.exports={createV3ProgressProjector};

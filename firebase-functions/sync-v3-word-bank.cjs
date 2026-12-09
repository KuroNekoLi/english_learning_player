'use strict';
const {isDeepStrictEqual}=require('node:util');
const {validateRecord}=require('./word-bank-snapshot.cjs');
const {runDomainProjection}=require('./sync-v3-domain.cjs');
function createV3WordBankProjector({db,FieldValue,logger=console}){
  return async (event,scope,sourceRecoveryToken)=>{
    const {uid,word,contextId}=event.params??{},id=scope==='wordBank'?word:contextId;
    if(!['wordBank','wordContexts'].includes(scope)||typeof id!=='string'||!id||id.length>128||id.includes('/'))throw new TypeError('Invalid word identity.');
    return runDomainProjection({db,FieldValue,uid,domain:'wordBank',eventId:event.id,operation:scope==='wordBank'?'project_word':'project_context',logger,sourceRecoveryToken,
      prepare:async({read,state,paths})=>{
        const path=paths.projectionKey(scope,id);
        const [source,prior]=await Promise.all([read('users/'+uid+'/'+scope+'/'+id),read(path)]);
        const record=source.exists?validateRecord(uid,scope,id,source.data()).record:null;
        const time=source.updateTime;
        if(source.exists&&(!Number.isSafeInteger(time?.seconds)||!Number.isInteger(time?.nanoseconds)))throw new Error('Source timestamp missing.');
        const marker={generation:state.generation,scope,id,exists:source.exists,
          sourceVersion:source.exists?time.seconds+':'+time.nanoseconds:null};
        const previous=prior.exists?prior.data():null;
        if(isDeepStrictEqual(previous,marker))return {};
        // A previously unknown deletion is still journaled to reconcile clients.
        const operation=source.exists?'upsert':'delete';
        return {events:[{entityScope:scope,entityId:id,operation,payload:{scope,id,operation,record}}],
          markers:[{path,data:marker}]};
      }});
  };
}
module.exports={createV3WordBankProjector};

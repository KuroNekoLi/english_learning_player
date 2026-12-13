'use strict';
const {collection,publicationView}=require('./scheduled-publication-view.cjs');
const hex=value=>typeof value==='string'&&/^[a-f0-9]{64}$/.test(value);

function scheduledDecisionPath(row){
 if(row?.scheduledDecisionId===undefined&&row?.scheduledBinding===undefined)return null;
 if(!hex(row.scheduledDecisionId)||!hex(row.scheduledBinding))throw new Error('SCHEDULED_PUBLICATION_UNVERIFIED');
 return collection+'/'+row.scheduledDecisionId;
}

/** Manual rows have no marker. Scheduled rows must resolve through the same
 * service-time decision that determines capacity and Physical Debit. */
async function scheduledPointer(read,row,owner,material){
 const path=scheduledDecisionPath(row);
 if(!path)return null;
 const snapshot=await read(path);
 const view=publicationView(snapshot?.exists?{body:snapshot.data(),createTime:snapshot.createTime,updateTime:snapshot.updateTime}:null,
  {id:row.scheduledDecisionId,binding:row.scheduledBinding,owner,material});
 if(view.status!=='VALID')throw new Error('SCHEDULED_PUBLICATION_UNVERIFIED');
 return view.pointer;
}
function verifyProjectedArtifact(pointer,row,role,sha){
 if(pointer&&(pointer[role]!==sha||row?.scheduledDecisionId!==pointer.decisionId||row?.scheduledBinding!==pointer.binding))
  throw Error('SCHEDULED_PUBLICATION_UNVERIFIED');
}
module.exports={scheduledDecisionPath,scheduledPointer,verifyProjectedArtifact};

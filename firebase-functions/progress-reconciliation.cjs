'use strict';

const { createHash } = require('node:crypto');
const { isDeepStrictEqual } = require('node:util');
const { validateProgressSnapshot } = require('./progress-snapshot.cjs');
const { buildSparseProgressSnapshot } = require('./account-snapshot-backfill.cjs');
const { firestoreDocumentSizeBytes, MAX_FIRESTORE_DOCUMENT_BYTES } = require('./account-snapshot.cjs');

function planProgressReconciliation({uid,state,catalog,current,source}) {
  if (!/^[A-Za-z0-9_-]{1,128}$/.test(uid)) throw new Error('Invalid owner.');
  validateProgressSnapshot(current);
  if (state.progressReady !== true || state.catalogReady !== true ||
      state.epoch !== current.epoch || catalog.epoch !== state.epoch ||
      catalog.highWater !== state.catalogRevision || current.highWater !== state.progressRevision) {
    throw new Error('Snapshot/state mismatch.');
  }
  const canonical=buildSparseProgressSnapshot({epoch:state.epoch,progressRevision:state.progressRevision,progress:source});
  for (const e of canonical.entries) {
    if (e.checkpoint.ownerId !== uid) throw new Error('Canonical owner mismatch.');
  }
  const old=new Map(current.entries.map(e=>[e.materialId,e]));
  const next=new Map(canonical.entries.map(e=>[e.materialId,e]));
  const active=new Set(catalog.materials.map(m=>m.id));
  const extra=current.entries.filter(e=>!next.has(e.materialId)).sort((a,b)=>a.materialId.localeCompare(b.materialId));
  const changed=canonical.entries.filter(e=>!old.has(e.materialId)||!isDeepStrictEqual(old.get(e.materialId),e));
  if(extra.some(e=>active.has(e.materialId))) throw new Error('Snapshot-only active material requires manual review.');
  if(changed.some(e=>old.has(e.materialId))) throw new Error('Divergent shared progress requires manual review.');
  const mutations=[...extra.map(e=>({operation:'delete',materialId:e.materialId})),
    ...changed.map(e=>({operation:'upsert',materialId:e.materialId,entry:e}))];
  if(mutations.length>200) throw new Error('Reconciliation exceeds bounded batch.');
  const revision=state.progressRevision+mutations.length;
  if(!Number.isSafeInteger(revision)) throw new Error('Revision overflow.');
  const snapshot={...canonical,revision,highWater:revision};
  if(firestoreDocumentSizeBytes(['users',uid,'snapshots','progress'],snapshot)>MAX_FIRESTORE_DOCUMENT_BYTES) throw new Error('Snapshot too large.');
  const basis={uid,epoch:state.epoch,catalogRevision:state.catalogRevision,current,canonical};
  const stable=v=>Array.isArray(v)?v.map(stable):v&&typeof v==='object'?Object.fromEntries(Object.keys(v).sort().map(k=>[k,stable(v[k])])):v;
  const planHash=createHash('sha256').update(JSON.stringify(stable(basis))).digest('hex');
  return {planHash,oldSnapshot:current,canonicalSnapshot:canonical,snapshot,mutations,extra:extra.length,missing:changed.length};
}

async function reconcileProgress({db,FieldValue,uid,expectedPlanHash}) {
  if (!/^[A-Za-z0-9_-]{1,128}$/.test(uid)) throw new Error('Invalid owner.');
  const root='users/'+uid;
  const sr=db.doc(root+'/syncV2/state'), cr=db.doc(root+'/snapshots/catalog'), pr=db.doc(root+'/snapshots/progress');
  return db.runTransaction(async tx=>{
    const [s,c,p,raw]=await Promise.all([tx.get(sr),tx.get(cr),tx.get(pr),tx.get(db.collection(root+'/progress'))]);
    if(!s.exists||!c.exists||!p.exists) throw new Error('Required snapshot missing.');
    const state=s.data();
    const plan=planProgressReconciliation({uid,state,catalog:c.data(),current:p.data(),source:raw.docs.map(d=>({id:d.id,fields:d.data()}))});
    if(expectedPlanHash===undefined) return plan;
    if(plan.planHash!==expectedPlanHash) throw new Error('Reconciliation plan changed.');
    if(!plan.mutations.length) return {changed:0,revision:state.progressRevision};
    for(const [i,m] of plan.mutations.entries()){
      const sequence=state.progressRevision+i+1;
      const id='e'+String(sequence).padStart(16,'0');
      tx.create(db.doc(root+'/syncV2/progressEvents/items/'+id),{
        protocolVersion:2,epoch:state.epoch,sequence,entityScope:'progress',entityId:m.materialId,
        operation:m.operation,payload:m.operation==='upsert'?m.entry:{materialId:m.materialId},
        createdAt:FieldValue.serverTimestamp(),
      });
    }
    tx.set(pr,plan.snapshot);
    tx.set(sr,{...state,progressRevision:plan.snapshot.revision,updatedAt:FieldValue.serverTimestamp()});
    return {changed:plan.mutations.length,removedFromProjection:plan.extra,addedToProjection:plan.missing,revision:plan.snapshot.revision};
  },expectedPlanHash===undefined?{readOnly:true}:undefined);
}
module.exports={planProgressReconciliation,reconcileProgress};

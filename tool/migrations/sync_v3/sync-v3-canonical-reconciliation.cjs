'use strict';
// Explicitly discard obsolete folder references, not content. Local rehearsal
// only: a real cutover must separately prove writer freeze and backup.
const {guard,captureSource,hash}=require('./sync-v3-migration-preparation.cjs');
const {sourceTarget,authoritativeRecord}=require('../../../firebase-functions/src/sync_v3/catalog.cjs');
const {buildV3Backfill}=require('./sync-v3-backfill.cjs');
async function previewCanonicalReconciliation({db,uid,generations,migrationId}){
  guard(db,uid);
  return planCanonicalReconciliation({uid,generations,migrationId,capture:await captureSource({db,uid})});
}
// Pure planner shared with the atomic migration; the original fixture-only
// read and mutation entrypoints keep their guard.
async function planCanonicalReconciliation({uid,generations,migrationId,capture}){
  const source=new Map(capture.rows.map(r=>[r.path,r]));
  const root='users/'+uid+'/',targets=new Map(),live={materials:[],folders:[]};
  const read=async path=>{const r=source.get(path.slice(root.length));return {exists:!!r,data:()=>r?.fields};};
  for(const r of capture.rows){
    if(!['materials','libraryChanges','standaloneSubtitleFiles'].includes(r.path.split('/')[0]))continue;
    const t=sourceTarget(r.path);
    if(t.scope!=='standaloneSubtitles')targets.set(t.scope+':'+t.id,t);
  }
  for(const t of targets.values()){
    const v=await authoritativeRecord({read,uid,target:t,generation:generations.catalog,sequence:0});
    if(v)live[t.scope].push(v);
  }
  const folders=new Set(live.folders.map(f=>f.id)),changes=[];
  for(const m of live.materials){
    const invalid=m.folderIds.filter(id=>!folders.has(id));
    if(!invalid.length)continue;
    const path='libraryChanges/materialFolders_'+m.id,r=source.get(path);
    if(!r||r.fields.ownerId!==uid||r.fields.entityId!==m.id||r.fields.field!=='materialFolders'||
      !Number.isSafeInteger(r.fields.revision)||r.fields.revision<1||r.fields.revision>=Number.MAX_SAFE_INTEGER)
      throw new Error('Invalid canonical placement evidence.');
    const deleted=invalid.map(id=>{
      const d=source.get('libraryChanges/folderDeleted_'+id);
      if(!d||d.fields.ownerId!==uid||d.fields.field!=='folderDeleted'||d.fields.entityId!==id||d.fields.value!=='1')
        throw new Error('Missing explicit folder deletion evidence.');
      return {path:d.path,version:d.version};
    });
    changes.push({path,version:r.version,deleted,fields:{...r.fields,value:JSON.stringify(m.folderIds.filter(id=>folders.has(id))),
      revision:r.fields.revision+1,opId:'wp37-'+hash({migrationId,path}).slice(0,32)}});
  }
  changes.sort((a,b)=>a.path.localeCompare(b.path));
  if(changes.length>200)throw new Error('Reconciliation exceeds bounded transaction.');
  const proposed=new Map(changes.map(c=>[c.path,c.fields]));
  const built=await buildV3Backfill({uid,generations,wordBaselineId:migrationId,sourceRows:capture.rows.map(r=>({...r,fields:proposed.get(r.path)??r.fields}))});
  const proof={uid,generations,migrationId,sourceHash:capture.sourceHash,changes,counts:built.counts,partitionBytes:built.catalogPartitionBytes};
  return {proof,planHash:hash(proof)};
}
async function applyCanonicalReconciliation({db,uid,plan,expectedPlanHash}){
  guard(db,uid);
  if(!plan?.proof||plan.proof.uid!==uid||plan.planHash!==expectedPlanHash||hash(plan.proof)!==expectedPlanHash)throw new Error('Reconciliation plan invalid.');
  const fresh=await previewCanonicalReconciliation({db,uid,generations:plan.proof.generations,migrationId:plan.proof.migrationId});
  if(fresh.planHash!==expectedPlanHash)throw new Error('Source changed before reconciliation.');
  const root='users/'+uid+'/',changes=fresh.proof.changes,versions=new Map();
  for(const c of changes){versions.set(c.path,c.version);for(const d of c.deleted)versions.set(d.path,d.version);}
  if(!changes.length)return {status:'NO_CHANGES',count:0};
  await db.runTransaction(async tx=>{
    const refs=[...versions.keys()];
    const docs=await Promise.all(refs.map(path=>tx.get(db.doc(root+path))));
    for(const [i,d] of docs.entries()){
      if(!d.exists||d.updateTime.seconds+':'+d.updateTime.nanoseconds!==versions.get(refs[i]))throw new Error('Reconciliation CAS mismatch.');
    }
    for(const c of changes)tx.set(db.doc(root+c.path),c.fields);
  },{maxAttempts:3});
  return {status:'RECONCILED_FIXTURE',count:changes.length};
}
module.exports={previewCanonicalReconciliation,applyCanonicalReconciliation,planCanonicalReconciliation};

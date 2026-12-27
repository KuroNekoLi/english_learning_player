'use strict';
// Local rehearsal only. The marker is NOT proof of a real production writer freeze.
const {isDeepStrictEqual}=require('node:util');
const {domainPaths,validateDomainState,MAX_ATTEMPTS}=require('../../../firebase-functions/src/sync_v3/domain.cjs');
const {guard,stable,hash,markerPath,captureSource,makeMigrationPlan}=require('./sync-v3-migration-preparation.cjs');
const DOMAINS=['catalog','progress','wordBank'];
const MAX_ATOMIC_DOCS=200,MAX_ATOMIC_BYTES=8*1024*1024;
const ID=/^[a-f0-9]{32}$/;
const equal=(a,b)=>isDeepStrictEqual(stable(a),stable(b));
function refs(db,uid,id){
  guard(db,uid);
  if(!ID.test(id??''))throw new TypeError('Invalid migration ID.');
  const state=DOMAINS.map(d=>db.doc(domainPaths(uid,d).state));
  const manifest=db.doc(domainPaths(uid,'catalog').manifest);
  const marker=db.doc(markerPath(uid,id));
  const control=db.doc('users/'+uid+'/syncV3Migrations/rehearsalControl');
  return {state,manifest,marker,control};
}
async function captureRehearsalBackup({db,uid}){
  guard(db,uid);
  const source=await captureSource({db,uid});
  const legacyPaths=['syncV2/state','syncV2/materialIdentityPolicy','snapshots/catalog','snapshots/progress','snapshots/wordBank'];
  const legacy=(await db.getAll(...legacyPaths.map(p=>db.doc('users/'+uid+'/'+p)))).map((d,i)=>({
    path:legacyPaths[i],exists:d.exists,...(d.exists?{fields:stable(d.data()),version:d.updateTime.seconds+':'+d.updateTime.nanoseconds}:{})}));
  // Only fixture projection sources and selected V2 pointers, not a full database backup.
  const payload=stable({uid,sourceHash:source.sourceHash,sourceRows:source.rows,legacy});
  return {payload,backupHash:hash(payload)};
}
async function beginRehearsal({db,uid,plan,backup}){
  const m=plan?.metadata??{},r=refs(db,uid,m.migrationId);
  if(m.uid!==uid||hash(m)!==plan.planHash||backup?.payload?.uid!==uid||
    backup.payload.sourceHash!==m.sourceHash||hash(backup.payload)!==backup.backupHash)
    throw new Error('Invalid rehearsal evidence.');
  const current=await captureRehearsalBackup({db,uid});
  if(current.backupHash!==backup.backupHash)throw new Error('Rehearsal backup no longer matches source.');
  await db.runTransaction(async tx=>{
    const docs=await Promise.all([tx.get(r.control),tx.get(r.marker),tx.get(r.manifest),...r.state.map(ref=>tx.get(ref))]);
    if(docs[0].exists||docs[2].exists||docs.slice(3).some(d=>d.exists)||docs[1].data()?.status!=='STAGED_VERIFIED'||
      docs[1].data()?.planHash!==plan.planHash)throw new Error('Rehearsal start rejected.');
    tx.create(r.control,{status:'FROZEN_FIXTURE',migrationId:m.migrationId,planHash:plan.planHash,backupHash:backup.backupHash,sourceHash:m.sourceHash});
  },{maxAttempts:MAX_ATTEMPTS});
  return {status:'FROZEN_FIXTURE',backupHash:backup.backupHash};
}
function verifyControl(v,plan,backup,status){
  if(v?.status!==status||v.migrationId!==plan.metadata.migrationId||v.planHash!==plan.planHash||
    v.backupHash!==backup.backupHash||v.sourceHash!==plan.metadata.sourceHash||
    hash(backup.payload)!==backup.backupHash)throw new Error('Rehearsal control mismatch.');
}
async function activateRehearsal({db,uid,plan,backup}){
  const m=plan.metadata,r=refs(db,uid,m.migrationId);
  if(m.uid!==uid||hash(m)!==plan.planHash||hash(plan.documents)!==m.documentsHash)throw new Error('Plan integrity mismatch.');
  const fresh=await makeMigrationPlan({db,uid,generations:m.generations,partitionCount:m.partitionCount,migrationId:m.migrationId});
  if(fresh.planHash!==plan.planHash)throw new Error('Source changed before activation.');
  const current=await captureRehearsalBackup({db,uid});
  if(current.backupHash!==backup.backupHash)throw new Error('Backup mismatch before activation.');
  if(fresh.documents.length>MAX_ATOMIC_DOCS||Buffer.byteLength(JSON.stringify(stable(fresh.documents)))>MAX_ATOMIC_BYTES)
    throw new Error('Atomic verification exceeds rehearsal bound.');
  // Re-read every staged document inside the same transaction as pointer creation.
  // All canonical writers must be externally frozen for a real cutover; fixture
  // captures are not a substitute for that gate.
  await db.runTransaction(async tx=>{
    const [control,marker,manifest,...states]=await Promise.all([tx.get(r.control),tx.get(r.marker),tx.get(r.manifest),...r.state.map(ref=>tx.get(ref))]);
    verifyControl(control.data(),plan,backup,'FROZEN_FIXTURE');
    const v=marker.data();
    if(v?.status!=='STAGED_VERIFIED'||v.planHash!==plan.planHash||v.sourceHash!==m.sourceHash||
      v.documentsHash!==m.documentsHash||v.documentCount!==fresh.documents.length||manifest.exists||states.some(d=>d.exists))
      throw new Error('Staging activation gate rejected.');
    for(let i=0;i<fresh.documents.length;i+=20){
      const group=fresh.documents.slice(i,i+20),docs=await Promise.all(group.map(d=>tx.get(db.doc(d.path))));
      if(docs.some((d,j)=>!d.exists||!equal(d.data(),group[j].data)))throw new Error('Atomic staged readback mismatch.');
    }
    for(const [i,domain] of DOMAINS.entries()){
      const state=validateDomainState(m.states[domain],domain);
      if(state.ready||state.revision!==0||state.retentionFloor!==0)throw new Error('Invalid initial state.');
      tx.create(r.state[i],{...state,ready:true});
    }
    tx.create(r.manifest,{protocolVersion:3,status:'ACTIVE',migrationId:m.migrationId,planHash:plan.planHash});
    tx.update(r.marker,{status:'ACTIVATED_FROZEN'});
    tx.update(r.control,{status:'ACTIVATED_FROZEN'});
  },{maxAttempts:MAX_ATTEMPTS});
  return {status:'ACTIVATED_FROZEN'};
}
async function finishRehearsal({db,uid,plan,backup,action}){
  if(!['release','rollback'].includes(action))throw new TypeError('Invalid rehearsal action.');
  const m=plan.metadata,r=refs(db,uid,m.migrationId);
  if(m.uid!==uid||hash(m)!==plan.planHash||hash(plan.documents)!==m.documentsHash)
    throw new Error('Plan integrity mismatch.');
  const current=await captureRehearsalBackup({db,uid});
  if(current.backupHash!==backup.backupHash)throw new Error('Source or V2 changed while frozen.');
  // No real production writes or user state are touched by this rehearsal.
  return db.runTransaction(async tx=>{
    const [control,marker,manifest,...states]=await Promise.all([tx.get(r.control),tx.get(r.marker),tx.get(r.manifest),...r.state.map(ref=>tx.get(ref))]);
    verifyControl(control.data(),plan,backup,'ACTIVATED_FROZEN');
    if(marker.data()?.status!=='ACTIVATED_FROZEN'||marker.data()?.planHash!==plan.planHash||
      manifest.data()?.status!=='ACTIVE'||manifest.data()?.planHash!==plan.planHash||
      manifest.data()?.migrationId!==m.migrationId||manifest.data()?.protocolVersion!==3)
      throw new Error('Activation proof mismatch.');
    for(const [i,d] of states.entries()){
      const domain=DOMAINS[i],expected={...plan.metadata.states[domain],ready:true};
      if(!d.exists||!equal(d.data(),expected)||!d.updateTime.isEqual(manifest.updateTime))
        throw new Error('Domain advanced or rewritten; automatic rollback or release refused.');
    }
    const status=action==='release'?'RELEASED_FIXTURE':'ROLLED_BACK_FIXTURE';
    if(action==='rollback'){
      tx.update(r.manifest,{status:'ROLLED_BACK'});
      for(const ref of r.state)tx.update(ref,{ready:false});
    }
    tx.update(r.control,{status});tx.update(r.marker,{status});
    return {status};
  },{maxAttempts:MAX_ATTEMPTS});
}
module.exports={captureRehearsalBackup,beginRehearsal,activateRehearsal,finishRehearsal};

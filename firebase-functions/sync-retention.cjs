'use strict';
const { createHash } = require('node:crypto');
const { isDeepStrictEqual } = require('node:util');
const { assertSnapshotFitsFirestore, validateAccountCatalogSnapshot } = require('./account-snapshot.cjs');
const { validateProgressSnapshot } = require('./progress-snapshot.cjs');

const RETENTION_DAYS = 30;
const MIN_TAIL = 100;
const BATCH_SIZE = 200;
const DAY = 86400000;

function validateScope(uid, nowMs) {
  if (typeof uid !== 'string' || !/^[A-Za-z0-9_-]{1,128}$/.test(uid)) throw new TypeError('Invalid retention owner scope.');
  if (!Number.isSafeInteger(nowMs) || nowMs <= 0) throw new TypeError('Invalid retention clock.');
}
function planCatalogRetention({uid, nowMs, state, catalog, progress, events}) {
  validateScope(uid, nowMs);
  validateAccountCatalogSnapshot(catalog);
  validateProgressSnapshot(progress);
  if (!state || state.catalogReady !== true || state.progressReady !== true ||
      state.epoch !== catalog.epoch || state.epoch !== progress.epoch ||
      state.catalogRevision !== catalog.highWater || state.progressRevision !== progress.highWater ||
      !Number.isSafeInteger(state.wordBankRevision) || state.wordBankRevision < 0 ||
      !Number.isSafeInteger(state.wordBankV2Revision ?? 0) || (state.wordBankV2Revision ?? 0) < 0 ||
      !Number.isSafeInteger(state.epoch + 1)) {
    throw new Error('Retention requires consistent ready snapshots and supported scope revisions.');
  }
  if (!Array.isArray(events) || events.length > BATCH_SIZE) throw new Error('Invalid retention page.');
  const cutoffMs = nowMs - RETENTION_DAYS * DAY;
  const candidates = [];
  let prior = null;
  for (const event of events) {
    if (!Number.isSafeInteger(event.sequence) || event.sequence < 1 || event.sequence > catalog.highWater ||
        event.id !== 'e' + String(event.sequence).padStart(16, '0') ||
        !Number.isSafeInteger(event.epoch) || event.epoch < 1 || event.epoch > state.epoch ||
        event.protocolVersion !== 2 || !Number.isFinite(event.createdAtMs) ||
        (prior !== null && event.sequence !== prior + 1)) throw new Error('Invalid or discontinuous retention journal page.');
    prior = event.sequence;
  }
  for (const event of events) {
    if (event.sequence > catalog.highWater - MIN_TAIL || event.createdAtMs >= cutoffMs) break;
    candidates.push({id:event.id,sequence:event.sequence,epoch:event.epoch,createdAtMs:event.createdAtMs});
  }
  const basis = {uid,epoch:state.epoch,catalogRevision:catalog.highWater,progressRevision:progress.highWater,wordBankRevision:state.wordBankRevision,wordBankV2Revision:state.wordBankV2Revision??0,candidates};
  return {...basis,retentionDays:RETENTION_DAYS,minimumTail:MIN_TAIL,
    planHash:createHash('sha256').update(JSON.stringify(basis)).digest('hex'),
    candidateCount:candidates.length,
    protected:['legacyEvents','catalogReceipts','progressReceipts','tombstones','libraryChanges']};
}
function refs(db, uid) {
  const root = 'users/' + uid;
  return {state:db.doc(root+'/syncV2/state'),catalog:db.doc(root+'/snapshots/catalog'),
    progress:db.doc(root+'/snapshots/progress'),
    progressSource:db.collection(root+'/progress'),
    events:db.collection(root+'/syncV2/catalogEvents/items').orderBy('sequence').limit(BATCH_SIZE)};
}
async function readPlan(tx,r,uid,nowMs) {
  const [sd,cd,pd,page,raw] = await Promise.all([tx.get(r.state),tx.get(r.catalog),tx.get(r.progress),tx.get(r.events),tx.get(r.progressSource)]);
  if (!sd.exists || !cd.exists || !pd.exists) throw new Error('Retention source snapshot missing.');
  const state=sd.data(),catalog=cd.data(),progress=pd.data();
  const events=page.docs.map(d=>{const v=d.data();return {id:d.id,sequence:v.sequence,epoch:v.epoch,protocolVersion:v.protocolVersion,createdAtMs:v.createdAt?.toMillis?.()};});
  const plan=planCatalogRetention({uid,nowMs,state,catalog,progress,events});
  const canonical=new Map(raw.docs.map(d=>[d.id,d.data()]));
  const projected=new Map(progress.entries.map(e=>[e.materialId,e]));
  const missing=[...canonical.keys()].filter(id=>!projected.has(id)).length;
  const extra=[...projected.keys()].filter(id=>!canonical.has(id)).length;
  const mismatched=[...projected].filter(([id,e])=>canonical.has(id)&&
    (canonical.get(id).revision!==e.revision || !isDeepStrictEqual(canonical.get(id).checkpoint,e.checkpoint))).length;
  plan.progressParity={sourceCount:canonical.size,snapshotCount:projected.size,missing,extra,mismatched};
  plan.blocked=missing+extra+mismatched>0;
  return {state,catalog,progress,page,plan};
}
async function previewCatalogRetention({db,uid,nowMs=Date.now()}) {
  validateScope(uid,nowMs);
  return db.runTransaction(async tx=>(await readPlan(tx,refs(db,uid),uid,nowMs)).plan,{readOnly:true});
}
async function applyCatalogRetention({db,FieldValue,uid,expectedPlanHash,nowMs=Date.now()}) {
  validateScope(uid,nowMs);
  if (typeof expectedPlanHash!=='string'||!/^[a-f0-9]{64}$/.test(expectedPlanHash)) throw new Error('A matching reviewed retention plan is required.');
  return db.runTransaction(async tx=>{
    const r=refs(db,uid);
    const {state,catalog,progress,page,plan}=await readPlan(tx,r,uid,nowMs);
    if(plan.planHash!==expectedPlanHash) throw new Error('Retention plan changed.');
    if(plan.candidateCount===0)return {deletedCount:0,epoch:state.epoch};
    if(plan.blocked)throw new Error('Progress snapshot parity must be restored before compaction.');
    const epoch=state.epoch+1;
    const nextCatalog={...catalog,epoch},nextProgress={...progress,epoch};
    assertSnapshotFitsFirestore(['users',uid,'snapshots','catalog'],nextCatalog);
    validateProgressSnapshot(nextProgress);
    tx.set(r.catalog,nextCatalog);tx.set(r.progress,nextProgress);
    tx.set(r.state,{...state,epoch,updatedAt:FieldValue.serverTimestamp()});
    const ids=new Set(plan.candidates.map(c=>c.id));
    for(const doc of page.docs)if(ids.has(doc.id))tx.delete(doc.ref);
    return {deletedCount:ids.size,epoch,catalogRevision:catalog.highWater};
  });
}
module.exports={RETENTION_DAYS,MIN_TAIL,BATCH_SIZE,planCatalogRetention,previewCatalogRetention,applyCatalogRetention};

'use strict';

const { publishWordBankSnapshot, chunkId, validateRecord } = require('./word-bank-snapshot.cjs');
const { firestoreDocumentSizeBytes } = require('./account-snapshot.cjs');
const { RETENTION_DAYS, MIN_TAIL, BATCH_SIZE } = require('./sync-retention.cjs');
const DAY = 86400000;
const COMPACT_AFTER = 100;
const CHUNK_GRACE_DAYS = 30;
const MANIFEST_GRACE_MS = DAY;
const MAX_PROOF_CHUNKS = 32;
const MAX_DELETE_BYTES = 4 * 1024 * 1024;
const CHUNK_PAGE_SIZE = 4;
const GENERATION = /^[a-f0-9]{32}$/;

function validateState(uid, state, manifest) {
  if (!state || state.wordBankReady !== true ||
      !Number.isSafeInteger(state.epoch) || state.epoch < 1 ||
      !Number.isSafeInteger(state.wordBankV2Revision) || state.wordBankV2Revision < 0 ||
      !manifest || manifest.schemaVersion !== 1 || manifest.ownerId !== uid ||
      typeof manifest.generation !== 'string' || !GENERATION.test(manifest.generation) ||
      !Number.isSafeInteger(manifest.revision) || manifest.revision < 0 ||
      manifest.revision > state.wordBankV2Revision ||
      !Number.isSafeInteger(manifest.chunkCount) || manifest.chunkCount < 0 ||
      manifest.chunkCount > MAX_PROOF_CHUNKS ||
      !Number.isSafeInteger(manifest.entryCount) || manifest.entryCount < 0 ||
      (manifest.chunkCount === 0) !== (manifest.entryCount === 0)) {
    throw new Error('Word bank retention requires a valid ready baseline.');
  }
}

function planWordBankRetention({uid, nowMs, state, manifest, events = [], chunks = [],
  manifestUpdatedAtMs}) {
  if (typeof uid !== 'string' || !/^[A-Za-z0-9_-]{1,128}$/.test(uid) ||
      !Number.isSafeInteger(nowMs) || nowMs <= 0) throw new Error('Invalid retention scope.');
  validateState(uid, state, manifest);
  if (events.length > BATCH_SIZE || chunks.length > BATCH_SIZE) throw new Error('Invalid retention page.');
  const threshold = Math.min(manifest.revision, state.wordBankV2Revision - MIN_TAIL);
  let prior = null;
  let eligible = true;
  const eventIds = [];
  for (const e of events) {
    if (!Number.isSafeInteger(e.sequence) || e.sequence < 1 ||
        e.sequence > state.wordBankV2Revision ||
        e.id !== 'e' + String(e.sequence).padStart(16,'0') ||
        e.protocolVersion !== 2 || !Number.isSafeInteger(e.epoch) ||
        e.epoch < 1 || e.epoch > state.epoch || !Number.isFinite(e.createdAtMs) ||
        (prior !== null && e.sequence !== prior + 1)) {
      throw new Error('Invalid or discontinuous word bank journal page.');
    }
    prior = e.sequence;
    if (e.sequence > threshold || e.createdAtMs >= nowMs - RETENTION_DAYS * DAY) eligible = false;
    if (eligible) eventIds.push(e.id);
  }
  const chunkIds = [];
  // Never reclaim a generation while a newly switched manifest may have readers.
  if (Number.isFinite(manifestUpdatedAtMs) && manifestUpdatedAtMs <= nowMs - MANIFEST_GRACE_MS) {
    for (const c of chunks) {
      if (c.ownerId === uid && c.schemaVersion === 1 &&
          typeof c.generation === 'string' && GENERATION.test(c.generation) &&
          c.generation !== manifest.generation &&
          Number.isSafeInteger(c.index) && c.index >= 0 && c.index < 10000 &&
          c.id === chunkId(c.generation,c.index) &&
          Number.isFinite(c.createdAtMs) && c.createdAtMs < nowMs - CHUNK_GRACE_DAYS * DAY) {
        chunkIds.push(c.id);
      }
    }
  }
  return {revision:state.wordBankV2Revision, snapshotRevision:manifest.revision,
    compact:state.wordBankV2Revision - manifest.revision >= COMPACT_AFTER, eventIds, chunkIds};
}

async function readBaseline(tx, manifestRef, uid, manifest) {
  const docs = await Promise.all(Array.from({length:manifest.chunkCount}, (_,i) =>
    tx.get(manifestRef.collection('wordBankChunks').doc(chunkId(manifest.generation,i)))));
  const seen = new Set();
  for (const [index,doc] of docs.entries()) {
    const c = doc.data();
    if (!doc.exists || c.schemaVersion !== 1 || c.ownerId !== uid ||
        c.generation !== manifest.generation || c.revision !== manifest.revision ||
        c.index !== index || !Array.isArray(c.entries) || c.entries.length === 0) {
      throw new Error('Word bank retention baseline is incomplete.');
    }
    for (const e of c.entries) {
      validateRecord(uid,e.scope,e.id,e.record);
      const key=e.scope+':'+e.id;
      if (seen.has(key)) throw new Error('Duplicate word bank baseline entry.');
      seen.add(key);
    }
  }
  if (seen.size !== manifest.entryCount) throw new Error('Word bank retention baseline count mismatch.');
}

function refs(db,uid) {
  const root='users/'+uid;
  return {state:db.doc(root+'/syncV2/state'),manifest:db.doc(root+'/snapshots/wordBank'),
    events:db.collection(root+'/syncV2/wordBankEvents/items')};
}

async function readPlan(tx,r,uid,nowMs) {
  const [sd,md]=await Promise.all([tx.get(r.state),tx.get(r.manifest)]);
  if (!sd.exists || sd.data().wordBankReady !== true) return {status:'not_ready'};
  if (!md.exists) throw new Error('Word bank retention manifest missing.');
  const state=sd.data(),manifest=md.data();
  validateState(uid,state,manifest);
  const manifestUpdatedAtMs=md.updateTime?.toMillis();
  const threshold=Math.min(manifest.revision,state.wordBankV2Revision-MIN_TAIL);
  const eventPage=threshold>0 ? await tx.get(r.events.where('sequence','<=',threshold).orderBy('sequence').limit(BATCH_SIZE)) : {docs:[]};
  const chunkPage=Number.isFinite(manifestUpdatedAtMs) && manifestUpdatedAtMs<=nowMs-MANIFEST_GRACE_MS
    ? await tx.get(r.manifest.collection('wordBankChunks').where('generation','!=',manifest.generation).limit(CHUNK_PAGE_SIZE))
    : {docs:[]};
  const events=eventPage.docs.map(d=>{const v=d.data();return {...v,id:d.id,createdAtMs:v.createdAt?.toMillis?.()};});
  const chunks=chunkPage.docs.map(d=>({...d.data(),id:d.id,createdAtMs:d.createTime?.toMillis?.()}));
  const plan=planWordBankRetention({uid,nowMs,state,manifest,events,chunks,manifestUpdatedAtMs});
  if (plan.eventIds.length || plan.chunkIds.length) await readBaseline(tx,r.manifest,uid,manifest);
  return {status:'ready',plan,eventPage,chunkPage};
}

async function runWordBankRetention({db,FieldValue,mode,uid,nowMs=Date.now(),logger=console}) {
  if (mode==='off') return {status:'disabled'};
  if (!['preview','apply'].includes(mode)) throw new Error('Unsupported word bank retention mode.');
  if (typeof uid!=='string'||!/^[A-Za-z0-9_-]{1,128}$/.test(uid)||
      !Number.isSafeInteger(nowMs)||nowMs<=0) throw new Error('Word bank retention requires a configured owner and clock.');
  const r=refs(db,uid);
  const inspected=await db.runTransaction(tx=>readPlan(tx,r,uid,nowMs),{readOnly:true});
  if (inspected.status!=='ready') return {status:inspected.status};
  const initial=inspected.plan;
  const preview={status:'preview',revision:initial.revision,snapshotRevision:initial.snapshotRevision,
    compact:initial.compact,eventCandidates:initial.eventIds.length,chunkCandidates:initial.chunkIds.length};
  logger.info('ELP_WORD_BANK_RETENTION_PREVIEW',preview);
  if (mode==='preview') return preview;
  if (initial.compact) {
    const next=await publishWordBankSnapshot({db,FieldValue,uid,maxChunks:MAX_PROOF_CHUNKS});
    // Never delete anything in the same invocation as a manifest switch.
    return {...preview,status:'compacted',snapshotRevision:next.revision,deletedEvents:0,deletedChunks:0};
  }
  if (!initial.eventIds.length&&!initial.chunkIds.length) return {...preview,status:'no_candidates',deletedEvents:0,deletedChunks:0};
  const result=await db.runTransaction(async tx=>{
    const current=await readPlan(tx,r,uid,nowMs);
    if (current.status!=='ready'||current.plan.compact) return {status:'deferred',deletedEvents:0,deletedChunks:0};
    const events=new Set(current.plan.eventIds),chunks=new Set(current.plan.chunkIds);
    let remaining=MAX_DELETE_BYTES,deletedEvents=0,deletedChunks=0;
    // Bound estimated document bytes plus conservative per-document index
    // overhead. Preserve a contiguous deletion prefix of eligible events.
    for(const [page,ids,isEvent] of [[current.eventPage,events,true],[current.chunkPage,chunks,false]]){
      for(const doc of page.docs){
        if(!ids.has(doc.id))continue;
        const size=firestoreDocumentSizeBytes(doc.ref.path.split('/'),doc.data())+32768;
        if(size>remaining)break;
        remaining-=size;
        tx.delete(doc.ref);
        if(isEvent)deletedEvents++;else deletedChunks++;
      }
    }
    return {status:'applied',deletedEvents,deletedChunks};
  });
  logger.info('ELP_WORD_BANK_RETENTION_APPLIED',result);
  return {...preview,...result};
}

module.exports={COMPACT_AFTER,CHUNK_GRACE_DAYS,MANIFEST_GRACE_MS,MAX_PROOF_CHUNKS,planWordBankRetention,runWordBankRetention};

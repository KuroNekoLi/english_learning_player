'use strict';
const {createHash,randomUUID}=require('node:crypto');
const {buildWordBankSnapshot,validateRecord,chunkId,MAX_PUBLICATION_MS}=require('./word-bank-snapshot.cjs');
const {domainPaths,validateDomainState,MAX_ATTEMPTS}=require('./sync-v3-domain.cjs');
const {validateEvent,wordBaselineRef,validateWordBaseline}=require('./sync-v3-retention.cjs');
const {firestoreDocumentSizeBytes,SNAPSHOT_SAFE_BYTES}=require('./account-snapshot.cjs');
const {markerPath,buildMarker,validateMarker,matchesManifest,RETIRED_GRACE_MS}=require('./sync-v3-baseline-gc.cjs');
const MAX_TAIL=200;
const stable=v=>Array.isArray(v)?v.map(stable):v&&typeof v==='object'?Object.fromEntries(Object.keys(v).sort().map(k=>[k,stable(v[k])])):v;
const digest=v=>createHash('sha256').update(JSON.stringify(stable(v))).digest('hex');
function buildBaseline({uid,syncGeneration,revision,words,contexts,baselineId=randomUUID().replaceAll('-','')}){
  const paths=domainPaths(uid,'wordBank');
  if(!Number.isSafeInteger(syncGeneration)||syncGeneration<1)throw new TypeError('Invalid word generation.');
  const sort=rows=>[...rows].sort((a,b)=>a.id.localeCompare(b.id));
  const built=buildWordBankSnapshot({uid,revision,generation:baselineId,words:sort(words),contexts:sort(contexts)});
  const chunks=built.chunks.map(c=>({...c,protocolVersion:3,syncGeneration}));
  for(const c of chunks)if(firestoreDocumentSizeBytes((paths.state+'/baselines/'+baselineId+'/chunks/'+chunkId(baselineId,c.index)).split('/'),c)>SNAPSHOT_SAFE_BYTES)
    throw new RangeError('Baseline chunk exceeds safe size.');
  return {manifest:{...built.manifest,protocolVersion:3,syncGeneration,digest:digest(chunks)},chunks};
}
function readEntries(uid,manifest,chunks){
  if(chunks.length!==manifest.chunkCount||digest(chunks)!==manifest.digest)throw new Error('Word baseline integrity mismatch.');
  const entries=new Map();
  for(const [i,c] of chunks.entries()){
    if(c.schemaVersion!==1||c.index!==i||c.ownerId!==uid||c.protocolVersion!==3||c.syncGeneration!==manifest.syncGeneration||
      c.generation!==manifest.generation||c.revision!==manifest.revision||!Array.isArray(c.entries))throw new Error('Invalid word chunk.');
    for(const e of c.entries){
      const v=validateRecord(uid,e.scope,e.id,e.record),key=v.scope+':'+v.id;
      if(entries.has(key))throw new Error('Duplicate word entry.');
      entries.set(key,v);
    }
  }
  if(entries.size!==manifest.entryCount)throw new Error('Word baseline count mismatch.');
  return entries;
}
async function publishWordBankBaseline({db,FieldValue,uid,now=Date.now,minimumTail=100}){
  if(!Number.isSafeInteger(minimumTail)||minimumTail<1||minimumTail>MAX_TAIL)throw new TypeError('Invalid baseline threshold.');
  const paths=domainPaths(uid,'wordBank'),sr=db.doc(paths.state),started=now();
  const capture=await db.runTransaction(async tx=>{
    const state=validateDomainState((await tx.get(sr)).data(),'wordBank');
    if(!state.ready)throw new Error('Word bank not ready.');
    const base=wordBaselineRef(paths,state);
    if(state.revision-state.baselineRevision<minimumTail)return null;
    const manifest=validateWordBaseline((await tx.get(db.doc(base))).data(),uid,state),chunks=[];
    for(let i=0;i<manifest.chunkCount;i+=100){
      const docs=await Promise.all(Array.from({length:Math.min(100,manifest.chunkCount-i)},(_,j)=>tx.get(db.doc(base+'/chunks/'+chunkId(manifest.generation,i+j)))));
      chunks.push(...docs.map(d=>d.data()));
    }
    const entries=readEntries(uid,manifest,chunks);
    const first=state.baselineRevision+1,end=Math.min(state.revision,state.baselineRevision+MAX_TAIL);
    const page=await tx.get(db.collection(paths.state+'/events').orderBy('__name__').startAt(paths.event(state.generation,first).split('/').at(-1))
      .endAt(paths.event(state.generation,end).split('/').at(-1)).limit(end-first+1));
    if(page.size!==end-first+1)throw new Error('Word baseline delta gap.');
    for(const [i,doc] of page.docs.entries()){
      const event=validateEvent(doc,paths,state,first+i),p=event.payload;
      if(!p||!['wordBank','wordContexts'].includes(p.scope)||p.scope!==event.entityScope||p.id!==event.entityId||p.operation!==event.operation)throw new Error('Invalid word event.');
      const key=p.scope+':'+p.id;
      if(event.operation==='delete'){if(p.record!==null)throw new Error('Invalid deletion.');entries.delete(key);}
      else entries.set(key,validateRecord(uid,p.scope,p.id,p.record));
    }
    return {state,end,oldManifest:manifest,entries:[...entries.values()]};
  },{readOnly:true});
  if(!capture)return {status:'no_candidates'};
  const {state,end,oldManifest,entries}=capture;
  const built=buildBaseline({uid,syncGeneration:state.generation,revision:end,
    words:entries.filter(e=>e.scope==='wordBank').map(e=>({id:e.id,fields:e.record})),
    contexts:entries.filter(e=>e.scope==='wordContexts').map(e=>({id:e.id,fields:e.record}))});
  const manifest=built.manifest,base=paths.state+'/baselines/'+manifest.generation;
  const buildRef=db.doc(markerPath(paths,manifest.generation));
  const marker=buildMarker(uid,manifest,started);
  await buildRef.create(marker);
  for(let i=0;i<built.chunks.length;i+=10){
    await db.runTransaction(async tx=>{
      const doc=await tx.get(buildRef),v=validateMarker(doc.data(),uid,manifest.generation);
      if(v.status!=='STAGING'||!matchesManifest(v,manifest)||now()-started>=MAX_PUBLICATION_MS||now()>=v.dueAtMs)
        throw new Error('Word baseline staging expired.');
      for(const c of built.chunks.slice(i,i+10))tx.create(db.doc(base+'/chunks/'+chunkId(manifest.generation,c.index)),c);
    },{maxAttempts:MAX_ATTEMPTS});
  }
  const verified=[];
  for(let i=0;i<manifest.chunkCount;i+=100){
    const docs=await db.getAll(...Array.from({length:Math.min(100,manifest.chunkCount-i)},(_,j)=>db.doc(base+'/chunks/'+chunkId(manifest.generation,i+j))));
    verified.push(...docs.map(d=>d.data()));
  }
  readEntries(uid,manifest,verified);
  await db.runTransaction(async tx=>{
    const previousRef=db.doc(markerPath(paths,state.baselineId));
    const [currentDoc,buildDoc,previousDoc]=await Promise.all([tx.get(sr),tx.get(buildRef),tx.get(previousRef)]);
    const current=validateDomainState(currentDoc.data(),'wordBank'),v=validateMarker(buildDoc.data(),uid,manifest.generation);
    if(v.status!=='STAGING'||!matchesManifest(v,manifest)||now()>=v.dueAtMs)throw new Error('Baseline build no longer eligible.');
    if(previousDoc.exists){
      const previous=validateMarker(previousDoc.data(),uid,state.baselineId);
      if(previous.status!=='ACTIVE'||!matchesManifest(previous,oldManifest))throw new Error('Old baseline lifecycle mismatch.');
    }
    if(now()-started>=MAX_PUBLICATION_MS||!current.ready||current.generation!==state.generation||
      current.baselineId!==state.baselineId||current.baselineRevision!==state.baselineRevision||
      current.retentionFloor>end||current.revision<end)throw new Error('Word baseline activation CAS failed.');
    tx.create(db.doc(base),manifest);
    tx.update(buildRef,{status:'ACTIVE',dueAtMs:FieldValue.delete()});
    // The initial migration baseline does not require a build marker; register
    // it at first retirement. Retire old pointer and activate new one atomically.
    const retired={...buildMarker(uid,oldManifest,started),status:'RETIRED',dueAtMs:now()+RETIRED_GRACE_MS};
    tx.set(previousRef,retired);
    tx.update(sr,{baselineId:manifest.generation,baselineRevision:end,baselineUpdatedAt:FieldValue.serverTimestamp()});
  },{maxAttempts:MAX_ATTEMPTS});
  return {status:'published',generation:state.generation,baselineRevision:end,entryCount:manifest.entryCount,chunkCount:manifest.chunkCount};
}
module.exports={buildBaseline,readEntries,publishWordBankBaseline};

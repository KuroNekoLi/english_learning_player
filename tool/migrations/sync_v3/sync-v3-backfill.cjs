'use strict';
const {domainPaths,initialDomainState}=require('../../../firebase-functions/src/sync_v3/domain.cjs');
const {sourceTarget,authoritativeRecord}=require('../../../firebase-functions/src/sync_v3/catalog.cjs');
const {splitCatalogSnapshot,partitionPath}=require('../../../firebase-functions/src/sync_v3/catalog-partitions.cjs');
const {buildSparseProgressSnapshot}=require('../../../firebase-functions/src/sync_v3/schemas/progress-snapshot.cjs');
const {buildBaseline}=require('../../../firebase-functions/src/sync_v3/word-bank-baseline.cjs');
const {chunkId}=require('../../../firebase-functions/src/sync_v3/schemas/word-bank-snapshot.cjs');
const {firestoreDocumentSizeBytes,SNAPSHOT_SAFE_BYTES}=require('../../../firebase-functions/src/sync_v3/schemas/account-snapshot.cjs');
// Pure construction only. Caller owns the real frozen capture and completeness proof.
async function buildV3Backfill({uid,generations,sourceRows,partitionCount=4,wordBaselineId}){
  const paths=Object.fromEntries(['catalog','progress','wordBank'].map(d=>[d,domainPaths(uid,d)]));
  if(!generations||Object.keys(paths).some(d=>!Number.isSafeInteger(generations[d])||generations[d]<1)||
    !Array.isArray(sourceRows))throw new TypeError('Invalid V3 backfill input.');
  const source=new Map(),targets=new Map(),progress=[],words=[],contexts=[];
  for(const row of sourceRows){
    const {path,fields}=row??{};
    if(typeof path!=='string'||!fields||typeof fields!=='object'||Array.isArray(fields)||source.has(path))throw new TypeError('Invalid or duplicate capture.');
    const [scope,id]=path.split('/');
    if(['materials','libraryChanges','standaloneSubtitleFiles'].includes(scope)){
      const t=sourceTarget(path);targets.set(t.scope+':'+t.id,t);
      if(fields.ownerId!==uid)throw new TypeError('Cross-owner catalog capture.');
    }else if(['progress','wordBank','wordContexts'].includes(scope)&&path.split('/').length===2&&id){
      if(scope==='progress'){
        if(fields.checkpoint?.ownerId!==uid||fields.checkpoint?.materialId!==id)throw new TypeError('Cross-owner or invalid progress capture.');
        progress.push({id,fields});
      }else (scope==='wordBank'?words:contexts).push({id,fields});
    }else throw new TypeError('Unsupported projection source.');
    source.set(path,fields);
  }
  const catalog={schemaVersion:1,epoch:generations.catalog,revision:0,highWater:0,materials:[],folders:[],standaloneSubtitles:[],tombstones:[]};
  const root='users/'+uid+'/';
  const read=async path=>{
    if(!path.startsWith(root))throw new Error('Capture scope mismatch.');
    const fields=source.get(path.slice(root.length));
    return {exists:fields!==undefined,data:()=>fields};
  };
  for(const t of [...targets.values()].sort((a,b)=>(a.scope+':'+a.id).localeCompare(b.scope+':'+b.id))){
    const record=await authoritativeRecord({read,uid,target:t,generation:generations.catalog,sequence:0});
    if(record)catalog[t.scope].push(record);else catalog.tombstones.push({scope:t.scope,id:t.id,revision:0});
  }
  const folders=new Map(catalog.folders.map(f=>[f.id,f])),roots=catalog.folders.filter(f=>!f.parentId);
  if(folders.size&&(roots.length!==1||roots[0].name!=='英文學習'))throw new Error('Catalog source root mismatch.');
  for(const folder of folders.values()){
    const seen=new Set([folder.id]);let parent=folder.parentId;
    while(parent){if(seen.has(parent)||!folders.has(parent))throw new Error('Catalog source hierarchy invalid.');seen.add(parent);parent=folders.get(parent).parentId;}
  }
  if(catalog.materials.some(m=>m.folderIds.some(id=>!folders.has(id))))throw new Error('Catalog source placement invalid.');
  const split=splitCatalogSnapshot({uid,snapshot:catalog,generation:generations.catalog,count:partitionCount});
  const progressSnapshot=buildSparseProgressSnapshot({epoch:generations.progress,progressRevision:0,progress});
  const progressPath=paths.progress.snapshot(generations.progress);
  if(firestoreDocumentSizeBytes(progressPath.split('/'),progressSnapshot)>SNAPSHOT_SAFE_BYTES)throw new RangeError('Progress baseline too large.');
  const word=buildBaseline({uid,syncGeneration:generations.wordBank,revision:0,words,contexts,...(wordBaselineId?{baselineId:wordBaselineId}:{})});
  const base=paths.wordBank.state+'/baselines/'+word.manifest.generation;
  const states={catalog:{...initialDomainState('catalog',generations.catalog),partitionCount},
    progress:initialDomainState('progress',generations.progress),
    wordBank:{...initialDomainState('wordBank',generations.wordBank),baselineId:word.manifest.generation,baselineRevision:0}};
  const documents=[...Object.entries(states).map(([domain,data])=>({path:paths[domain].state,data})),
    ...split.parts.map(part=>({path:partitionPath(uid,generations.catalog,part.index,partitionCount),data:part})),
    {path:progressPath,data:progressSnapshot},{path:base,data:word.manifest},
    ...word.chunks.map(c=>({path:base+'/chunks/'+chunkId(word.manifest.generation,c.index),data:c}))];
  return {documents,states,counts:{materials:catalog.materials.length,folders:catalog.folders.length,
    standaloneSubtitles:catalog.standaloneSubtitles.length,tombstones:catalog.tombstones.length,
    progress:progressSnapshot.entries.length,words:words.length,contexts:contexts.length},catalogPartitionBytes:split.bytes};
}
module.exports={buildV3Backfill};

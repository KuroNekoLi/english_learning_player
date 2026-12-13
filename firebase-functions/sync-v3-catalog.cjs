'use strict';
const {scheduledPointer,verifyProjectedArtifact}=require('./scheduled-publication-reader.cjs');
const {isDeepStrictEqual}=require('node:util');
const {applyCatalogMutation}=require('./catalog-projector.cjs');
const {runDomainProjection}=require('./sync-v3-domain.cjs');
const {partitionIndex,partitionPath,assertPartition}=require('./sync-v3-catalog-partitions.cjs');
const ID=/^[A-Za-z0-9_-]{1,128}$/;
const SCOPES=['materials','folders','standaloneSubtitles'];
const LIBRARY=/^(materialTitle|materialFolders|materialDeleted|folderName|folderParent|folderDeleted)_([A-Za-z0-9_-]{1,128})$/;
function sourceTarget(path){
  const a=path.split('/');
  if(a[0]==='materials'&&ID.test(a[1]??'')&&(a.length===2||(a.length===4&&
      ((a[2]==='subtitleTracks'&&['en','zh'].includes(a[3]))||(a[2]==='learningDocuments'&&a[3]==='current')))))return {scope:'materials',id:a[1]};
  if(a.length===2&&a[0]==='standaloneSubtitleFiles'&&ID.test(a[1]??''))return {scope:'standaloneSubtitles',id:a[1]};
  if(a.length===2&&a[0]==='libraryChanges'){
    const m=LIBRARY.exec(a[1]);if(m)return {scope:m[1].startsWith('folder')?'folders':'materials',id:m[2]};
  }
  throw new TypeError('Unsupported catalog source path.');
}
function uniqueTargets(targets){
  if(!Array.isArray(targets)||!targets.length||targets.length>80)throw new TypeError('Invalid targets.');
  const map=new Map();
  for(const t of targets){
    if(!t||!SCOPES.includes(t.scope)||typeof t.id!=='string'||!ID.test(t.id))throw new TypeError('Invalid target.');
    map.set(t.scope+':'+t.id,t);
  }
  return [...map.values()];
}
function empty(g){return {schemaVersion:1,epoch:g,revision:0,highWater:0,materials:[],folders:[],standaloneSubtitles:[],tombstones:[]};}
async function authoritativeRecord({read,readDecision=read,uid,target,generation,sequence}){
  const {scope,id}=target,root='users/'+uid+'/';
  const source=async path=>{
    const d=await read(root+path);if(!d.exists)return null;
    const v=d.data();if(v.ownerId!==uid)throw new TypeError('Cross-owner source.');
    return v;
  };
  const library=async field=>{
    const v=await source('libraryChanges/'+field+'_'+id);
    if(v&&(v.field!==field||v.entityId!==id))throw new TypeError('Invalid library identity.');
    return v;
  };
  let tmp=empty(generation),n=0;
  const apply=(scope,id,entity)=>{tmp=applyCatalogMutation(tmp,{scope,id,operation:'upsert',entity},++n);};
  if(scope==='materials'){
    const [material,deleted,title,folders,en,zh,learning]=await Promise.all([
      source('materials/'+id),library('materialDeleted'),library('materialTitle'),library('materialFolders'),
      source('materials/'+id+'/subtitleTracks/en'),source('materials/'+id+'/subtitleTracks/zh'),
      source('materials/'+id+'/learningDocuments/current')]);
    if(!material||deleted)return null;
    const pointer=await scheduledPointer(readDecision,material,uid,id);
    if(pointer){
      verifyProjectedArtifact(pointer,material,'media',material.assetSha256);
      for(const track of [en,zh])verifyProjectedArtifact(pointer,track,'subtitle',track?.sha256);
      verifyProjectedArtifact(pointer,learning,'learning',learning?.sha256);
    }
    apply('materials',id,material);
    if(title)apply('library',id,title);
    if(folders)apply('library',id,folders);
    for(const [slot,record] of [['en',en],['zh',zh]]){
      if(!record)continue;
      if(record.materialId!==id||typeof record.languageTag!=='string'||!record.languageTag.toLowerCase().startsWith(slot))throw new TypeError('Invalid subtitle identity.');
      apply('subtitles',id+':'+slot,record);
    }
    if(learning){if(learning.materialId!==id)throw new TypeError('Invalid learning identity.');apply('learning',id+':current',learning);}
    return {...tmp.materials[0],revision:sequence};
  }
  if(scope==='folders'){
    const [name,parent,deleted]=await Promise.all([library('folderName'),library('folderParent'),library('folderDeleted')]);
    if(deleted||!name)return null;
    apply('library',id,name);if(parent)apply('library',id,parent);
    return tmp.folders[0];
  }
  const record=await source('standaloneSubtitleFiles/'+id);
  if(!record)return null;
  apply(scope,id,record);return tmp.standaloneSubtitles[0];
}
function equivalent(scope,prior,next){
  if(!prior||!next)return prior===next;
  return scope==='materials'?isDeepStrictEqual({...prior,revision:0},{...next,revision:0}):isDeepStrictEqual(prior,next);
}
function buildCatalogPlan({uid,state,list,parts,records}){
  const count=state.partitionCount,events=[],dirty=new Set();
  for(let i=0;i<list.length;i++){
    const {scope,id}=list[i],index=partitionIndex(scope,id,count),snap=parts.get(index).part.snapshot;
    const prior=snap[scope].find(x=>x.id===id)??null,hasTombstone=snap.tombstones.some(t=>t.scope===scope&&t.id===id);
    let next=records[i];
    if(equivalent(scope,prior,next)&&(next!==null?!hasTombstone:hasTombstone))continue;
    const sequence=state.revision+events.length+1;
    if(next&&scope==='materials')next={...next,revision:sequence};
    snap[scope]=snap[scope].filter(x=>x.id!==id);
    snap.tombstones=snap.tombstones.filter(t=>t.scope!==scope||t.id!==id);
    if(next)snap[scope].push(next);else snap.tombstones.push({scope,id,revision:sequence});
    snap.revision=snap.highWater=sequence;dirty.add(index);
    events.push({entityScope:scope,entityId:id,operation:next?'upsert':'delete',payload:{scope,id,record:next}});
  }
  const snapshots=[...dirty].map(index=>{
    const {path,part}=parts.get(index);
    assertPartition(uid,part,{generation:state.generation,count,revision:state.revision+events.length});
    return {path,data:part};
  });
  return {events,snapshots};
}
function createV3CatalogProjector({db,FieldValue,logger=console}){
  return async ({uid,eventId,targets,publicationId,sourceRecoveryToken})=>runDomainProjection({
    db,FieldValue,uid,domain:'catalog',eventId,operation:publicationId?'publication':'catalog_change',logger,publicationId,sourceRecoveryToken,
    prepare:async({read,readDecision,state})=>{
      const list=uniqueTargets(targets),count=state.partitionCount;
      const indexes=[...new Set(list.map(t=>partitionIndex(t.scope,t.id,count)))];
      const parts=new Map(await Promise.all(indexes.map(async index=>{
        const path=partitionPath(uid,state.generation,index,count),doc=await read(path);
        if(!doc.exists)throw new Error('Missing catalog partition.');
        const part=doc.data();assertPartition(uid,part,{generation:state.generation,count,revision:state.revision});
        if(part.index!==index)throw new Error('Partition index mismatch.');
        return [index,{path,part}];
      })));
      const records=await Promise.all(list.map(target=>authoritativeRecord({read,readDecision,uid,target,generation:state.generation,sequence:0})));
      return buildCatalogPlan({uid,state,list,parts,records});
    }});
}
module.exports={sourceTarget,uniqueTargets,authoritativeRecord,equivalent,buildCatalogPlan,createV3CatalogProjector};

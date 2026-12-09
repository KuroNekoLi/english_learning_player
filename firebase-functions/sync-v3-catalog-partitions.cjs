'use strict';
const {createHash}=require('node:crypto');
const {validateAccountCatalogSnapshot,firestoreDocumentSizeBytes,SNAPSHOT_SAFE_BYTES}=require('./account-snapshot.cjs');
const {domainPaths}=require('./sync-v3-domain.cjs');
const DEFAULT_PARTITION_COUNT=4,SCOPES=['materials','folders','standaloneSubtitles'];
const countOK=n=>[1,2,4,8,16,32,64].includes(n);
const int=(n,min=0)=>Number.isSafeInteger(n)&&n>=min;
function partitionIndex(scope,id,count=4){
  if(['subtitles','learning'].includes(scope))scope='materials';
  if(!SCOPES.includes(scope)||typeof id!=='string'||!/^[A-Za-z0-9_-]{1,128}$/.test(id)||!countOK(count))throw new TypeError('Invalid partition key.');
  return createHash('sha256').update(scope+'\n'+id).digest().readUInt32BE(0)%count;
}
function partitionPath(uid,generation,index,count=4){
  if(!int(generation,1)||!int(index)||!countOK(count)||index>=count)throw new TypeError('Invalid partition path.');
  return domainPaths(uid,'catalog').state+'/snapshots/g'+generation+'-p'+String(index).padStart(2,'0');
}
function assertUnique(s){
  for(const scope of [...SCOPES,'tombstones']){
    const seen=new Set();
    for(const item of s[scope]){
      const key=scope==='tombstones'?item.scope+':'+item.id:item.id;
      if(seen.has(key))throw new Error('Duplicate catalog record.');
      seen.add(key);
    }
  }
}
function assertPartition(uid,part,{generation,count,revision}){
  if(!part||part.protocolVersion!==3||part.domain!=='catalog'||part.generation!==generation||
    part.partitionCount!==count||!int(part.index)||part.index>=count)throw new Error('Invalid partition envelope.');
  const s=validateAccountCatalogSnapshot(part.snapshot);
  if(s.epoch!==generation||s.highWater>revision)throw new Error('Partition watermark mismatch.');
  assertUnique(s);
  for(const scope of [...SCOPES,'tombstones'])for(const item of s[scope])
    if(partitionIndex(scope==='tombstones'?item.scope:scope,item.id,count)!==part.index)throw new Error('Misrouted catalog record.');
  const bytes=firestoreDocumentSizeBytes(partitionPath(uid,generation,part.index,count).split('/'),part);
  if(bytes>SNAPSHOT_SAFE_BYTES)throw Object.assign(new RangeError('Catalog partition exceeds safe size.'),{code:'catalog_partition_rebuild_required'});
  return bytes;
}
function empty(generation,revision){return {schemaVersion:1,epoch:generation,revision,highWater:revision,materials:[],folders:[],standaloneSubtitles:[],tombstones:[]};}
function splitCatalogSnapshot({uid,snapshot,generation,count=4}){
  validateAccountCatalogSnapshot(snapshot);assertUnique(snapshot);
  if(!int(generation,1)||!countOK(count))throw new TypeError('Invalid partition configuration.');
  const parts=Array.from({length:count},(_,index)=>({protocolVersion:3,domain:'catalog',generation,partitionCount:count,index,snapshot:empty(generation,snapshot.highWater)}));
  for(const scope of [...SCOPES,'tombstones'])for(const item of snapshot[scope])
    parts[partitionIndex(scope==='tombstones'?item.scope:scope,item.id,count)].snapshot[scope].push(structuredClone(item));
  return {parts,bytes:parts.map(p=>assertPartition(uid,p,{generation,count,revision:snapshot.highWater}))};
}
function combineCatalogPartitions({uid,parts,generation,count=4,revision}){
  if(!Array.isArray(parts)||parts.length!==count||!countOK(count)||!int(generation,1)||!int(revision))throw new Error('Incomplete partition set.');
  const seen=new Set(),snapshot=empty(generation,revision);
  for(const part of parts){
    assertPartition(uid,part,{generation,count,revision});
    if(seen.has(part.index))throw new Error('Duplicate partition.');
    seen.add(part.index);
    for(const scope of [...SCOPES,'tombstones'])snapshot[scope].push(...structuredClone(part.snapshot[scope]));
  }
  assertUnique(snapshot);return validateAccountCatalogSnapshot(snapshot);
}
module.exports={DEFAULT_PARTITION_COUNT,partitionIndex,partitionPath,assertPartition,splitCatalogSnapshot,combineCatalogPartitions};

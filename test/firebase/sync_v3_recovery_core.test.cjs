'use strict';
const {test}=require('node:test');
const assert=require('node:assert/strict');
const {domainPaths,initialDomainState,runDomainProjection}=require('../../firebase-functions/sync-v3-domain.cjs');
const {splitCatalogSnapshot,combineCatalogPartitions,partitionPath,partitionIndex}=require('../../firebase-functions/sync-v3-catalog-partitions.cjs');
const {createV3CatalogProjector,sourceTarget}=require('../../firebase-functions/sync-v3-catalog.cjs');
const {createV3ProgressProjector}=require('../../firebase-functions/sync-v3-progress.cjs');
const {createV3WordBankProjector}=require('../../firebase-functions/sync-v3-word-bank.cjs');
const uid='fixture-owner',root='users/'+uid+'/',logger={info(){}},FieldValue={serverTimestamp:()=>123};
const c=domainPaths(uid,'catalog'),p=domainPaths(uid,'progress'),w=domainPaths(uid,'wordBank');
const empty=(g=1)=>({schemaVersion:1,epoch:g,revision:0,highWater:0,materials:[],folders:[],standaloneSubtitles:[],tombstones:[]});
function fixture(){
  const rows=new Map(),reads=[],writes=[];let version=0,options;
  const put=(path,data)=>rows.set(path,{data:structuredClone(data),version:++version});
  const get=path=>structuredClone(rows.get(path)?.data);
  const db={doc:path=>({path}),runTransaction:async(fn,opts)=>{
    options=opts;const pending=new Map();
    const tx={get:async ref=>{
      assert.equal(pending.size,0,'read after write');
      reads.push(ref.path);const row=rows.get(ref.path);
      return {exists:!!row,data:()=>structuredClone(row?.data),updateTime:{seconds:row?.version??0,nanoseconds:0}};
    },set:(ref,data)=>pending.set(ref.path,structuredClone(data)),
      create:(ref,data)=>{assert.ok(!rows.has(ref.path)&&!pending.has(ref.path),'create conflict');pending.set(ref.path,structuredClone(data));},
      update:(ref,data)=>{assert.ok(rows.has(ref.path));pending.set(ref.path,{...get(ref.path),...data});}};
    const result=await fn(tx);
    for(const [path,data] of pending){writes.push(path);put(path,data);}
    return result;
  }};
  put(c.state,{...initialDomainState('catalog'),ready:true,partitionCount:4});
  put(p.state,{...initialDomainState('progress',2),ready:true});
  put(p.snapshot(2),{schemaVersion:1,epoch:2,revision:0,highWater:0,entries:[]});
  put(w.state,{...initialDomainState('wordBank',3),ready:true});
  for(const part of splitCatalogSnapshot({uid,snapshot:empty(),generation:1}).parts)put(partitionPath(uid,1,part.index),part);
  const material={ownerId:uid,materialId:'lesson',status:'cloudReady',title:'Lesson',audioAssetId:'asset',assetSha256:'a'.repeat(64),byteLength:100,mediaType:'audio/mpeg'};
  const catalog=()=>combineCatalogPartitions({uid,generation:1,revision:get(c.state).revision,
    parts:Array.from({length:4},(_,i)=>get(partitionPath(uid,1,i)))});
  return {db,rows,put,get,reads,writes,material,catalog,options:()=>options,clear:()=>{reads.length=0;writes.length=0;}};
}
test('receipt-first duplicate reads only receipt; independent progress generation and state',async()=>{
  const f=fixture(),project=createV3ProgressProjector({...f,FieldValue,logger});
  f.put(root+'progress/lesson',{revision:1,checkpoint:{ownerId:uid,materialId:'lesson',positionMs:12}});
  const event={id:'progress-one',params:{uid,materialId:'lesson'}};
  assert.equal((await project(event)).sequence,1);
  assert.equal(f.get(p.snapshot(2)).entries[0].checkpoint.positionMs,12);
  assert.equal(f.get(c.state).revision,0);assert.equal(f.get(w.state).revision,0);
  assert.equal(f.options().maxAttempts,3);
  f.clear();
  for(let i=0;i<10;i++)assert.equal((await project(event)).duplicate,true);
  assert.equal(f.reads.length,10);assert.equal(f.writes.length,0);
  assert.ok(f.reads.every(path=>path===p.receipt(event.id)));
});
test('catalog authoritative aggregation, dirty partition and late events do not revive deletion',async()=>{
  const f=fixture(),project=createV3CatalogProjector({...f,FieldValue,logger}),target=sourceTarget('materials/lesson/subtitleTracks/en');
  f.put(root+'materials/lesson',f.material);
  f.put(root+'materials/lesson/subtitleTracks/en',{ownerId:uid,materialId:'lesson',languageTag:'en',sha256:'b'.repeat(64),byteLength:20,revision:1,offsetMs:0});
  const run=id=>project({uid,eventId:id,targets:[target,target]});
  await run('publish');assert.equal(f.catalog().materials[0].subtitleTracks.length,1);
  assert.equal(f.writes.filter(path=>path.includes('/snapshots/')).length,1);
  f.clear();await run('late-child');assert.equal(f.get(c.state).revision,1);
  assert.deepEqual(f.writes,[c.receipt('late-child')]);
  f.put(root+'libraryChanges/materialDeleted_lesson',{ownerId:uid,field:'materialDeleted',entityId:'lesson',revision:1,opId:'delete',value:'1'});
  await run('delete');assert.equal(f.catalog().materials.length,0);
  await run('late-after-delete');assert.equal(f.get(c.state).revision,2);
  f.rows.delete(root+'libraryChanges/materialDeleted_lesson');
  await run('recreate');assert.equal(f.catalog().materials.length,1);assert.equal(f.get(c.state).revision,3);
  assert.equal(f.get(p.state).revision,0);
});
test('word bank authoritative version marker and delete/recreate',async()=>{
  const f=fixture(),project=createV3WordBankProjector({...f,FieldValue,logger});
  const path=root+'wordBank/example',word={schemaVersion:1,ownerId:uid,word:'example',payload:'{}',revision:1,savedAtMs:1,opId:'a'.repeat(32)};
  const run=id=>project({id,params:{uid,word:'example'}},'wordBank');
  f.put(path,word);await run('first');await run('late');assert.equal(f.get(w.state).revision,1);
  f.rows.delete(path);await run('delete');assert.equal(f.get(w.event(3,2)).operation,'delete');
  f.put(path,word);await run('recreate');assert.equal(f.get(w.state).revision,3);
  assert.equal(f.get(c.state).revision,0);
});
test('invalid cross-domain read and not-ready state leave no writes',async()=>{
  const f=fixture(),opts={db:f.db,FieldValue,uid,domain:'progress',eventId:'bad',operation:'test',logger};
  await assert.rejects(runDomainProjection({...opts,prepare:({read})=>read(c.state)}),/Cross-domain/);
  assert.equal(f.writes.length,0);
  f.put(p.state,initialDomainState('progress',2));
  await assert.rejects(runDomainProjection({...opts,prepare:async()=>({})}),/not ready/);
  assert.equal(f.writes.length,0);
});
test('partition roundtrip rejects missing, duplicate and misrouted partitions',()=>{
  const f=fixture(),snap=empty();
  snap.folders.push({id:'root',name:'Root',parentId:null,libraryFields:{}});
  const {parts}=splitCatalogSnapshot({uid,snapshot:snap,generation:1});
  const merge=parts=>combineCatalogPartitions({uid,parts,generation:1,revision:0});
  assert.deepEqual(merge(parts),snap);
  assert.throws(()=>merge(parts.slice(1)),/Incomplete/);
  assert.throws(()=>merge([parts[0],parts[0],parts[2],parts[3]]),/Duplicate/);
  const index=partitionIndex('folders','root',4),other=(index+1)%4;
  parts[other].snapshot.folders.push(parts[index].snapshot.folders.pop());
  assert.throws(()=>merge(parts),/Misrouted/);
});

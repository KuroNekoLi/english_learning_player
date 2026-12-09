'use strict';
const {test}=require('node:test');
const assert=require('node:assert/strict');
const {domainPaths,initialDomainState,runDomainProjection}=require('../../firebase-functions/sync-v3-domain.cjs');
const {splitCatalogSnapshot,combineCatalogPartitions,partitionPath,partitionIndex}=require('../../firebase-functions/sync-v3-catalog-partitions.cjs');
const {createV3CatalogProjector,sourceTarget}=require('../../firebase-functions/sync-v3-catalog.cjs');
const {createV3ProgressProjector}=require('../../firebase-functions/sync-v3-progress.cjs');
const {createV3WordBankProjector}=require('../../firebase-functions/sync-v3-word-bank.cjs');
const uid='fixture-owner',root='users/'+uid+'/',logger={info(){}},DELETED='__fixture_delete__',FieldValue={serverTimestamp:()=>123,delete:()=>DELETED};
const c=domainPaths(uid,'catalog'),p=domainPaths(uid,'progress'),w=domainPaths(uid,'wordBank');
const empty=(g=1)=>({schemaVersion:1,epoch:g,revision:0,highWater:0,materials:[],folders:[],standaloneSubtitles:[],tombstones:[]});
function fixture(){
  const rows=new Map(),reads=[],writes=[];let version=0,options;
  const put=(path,data)=>rows.set(path,{data:structuredClone(data),version:++version});
  const get=path=>structuredClone(rows.get(path)?.data);
  const snapshot=path=>{
    const row=rows.get(path);
    return {id:path.split('/').at(-1),ref:{path},exists:!!row,data:()=>structuredClone(row?.data),
      updateTime:{seconds:row?.version??0,nanoseconds:0}};
  };
  function query(path){
    let start='',end='\uffff',max=Infinity,filters=[],order='__name__';
    const q={query:true,path,where:(field,op,value)=>{filters.push({field,op,value});return q;},
      orderBy:field=>{order=field;return q;},startAt:v=>{start=v;return q;},endAt:v=>{end=v;return q;},limit:v=>{max=v;return q;},
      get:async()=>{
        const docs=[...rows.keys()].filter(p=>p.startsWith(path+'/')&&!p.slice(path.length+1).includes('/')).map(snapshot)
          .filter(d=>d.id>=start&&d.id<=end&&filters.every(({field,op,value})=>{
            const v=d.data()[field];return op==='in'?value.includes(v):op==='<='?typeof v==='number'&&v<=value:op==='=='?v===value:false;
          })).sort((a,b)=>order==='__name__'?a.id.localeCompare(b.id):a.data()[order]-b.data()[order]).slice(0,max);
        reads.push(...docs.map(d=>d.ref.path));return {docs,size:docs.length,empty:!docs.length};
      }};return q;
  }
  const db={doc:path=>({path,get:async()=>{reads.push(path);return snapshot(path);},collection:id=>query(path+'/'+id)}),
    collection:query,getAll:async(...refs)=>refs.map(r=>snapshot(r.path)),
    batch:()=>{const pending=new Map();return {create:(r,v)=>{assert.ok(!rows.has(r.path));pending.set(r.path,v);},
      commit:async()=>{for(const [path,v] of pending){writes.push(path);put(path,v);}}};},
    runTransaction:async(fn,opts)=>{
    options=opts;const pending=new Map();
    const tx={get:async ref=>{
      assert.equal(pending.size,0,'read after write');
      if(ref.query)return ref.get();
      reads.push(ref.path);return snapshot(ref.path);
    },set:(ref,data)=>pending.set(ref.path,structuredClone(data)),
      create:(ref,data)=>{assert.ok(!rows.has(ref.path)&&!pending.has(ref.path),'create conflict');pending.set(ref.path,structuredClone(data));},
      delete:ref=>pending.set(ref.path,null),
      update:(ref,data)=>{assert.ok(rows.has(ref.path));const next={...get(ref.path),...data};
        for(const [k,v] of Object.entries(next))if(v===DELETED)delete next[k];pending.set(ref.path,next);}};
    const result=await fn(tx);
    for(const [path,data] of pending){writes.push(path);if(data===null)rows.delete(path);else put(path,data);}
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
  return {db,rows,put,get,snapshot,reads,writes,material,catalog,options:()=>options,clear:()=>{reads.length=0;writes.length=0;}};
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


const {createPublicationInboxWorker,dispatchCatalogSource,inboxPath,routePath}=require('../../firebase-functions/sync-v3-publication-inbox.cjs');
const {createSourceRecovery}=require('../../firebase-functions/sync-v3-source-recovery.cjs');
const {buildV3Backfill}=require('../../firebase-functions/sync-v3-backfill.cjs');
const {buildBaseline,readEntries,publishWordBankBaseline}=require('../../firebase-functions/sync-v3-word-bank-baseline.cjs');
const {retainDomain}=require('../../firebase-functions/sync-v3-retention.cjs');
const {readExplorerCatalogV3,commitExplorerCatalogV3}=require('../../firebase-functions/sync-v3-explorer.cjs');
const {chunkId}=require('../../firebase-functions/word-bank-snapshot.cjs');
const word={schemaVersion:1,ownerId:uid,word:'example',payload:'{}',revision:1,savedAtMs:1,opId:'a'.repeat(32)};
const change=(field,id,value,revision=1)=>({ownerId:uid,schemaVersion:1,field,entityId:id,value,revision,opId:'op-'+revision});
const inbox={protocolVersion:3,ownerId:uid,inboxId:'inbox1',materialId:'lesson',publicationId:'pub1',
  publicationGeneration:1,payloadHash:'a'.repeat(64),sourcePaths:['materials/lesson'],status:'PENDING',attempts:0,dueAtMs:0};

test('publication inbox matches exact source version; late edits are independent; finalization recovers committed receipt',async()=>{
  const f=fixture(),projectCatalog=createV3CatalogProjector({...f,FieldValue,logger}),path=inboxPath(uid,'inbox1'),relativePath='materials/lesson';
  let now=10000;
  f.put(path,inbox);
  f.put(root+relativePath,f.material);
  // Same commit timestamp is simulated explicitly; fake does not emulate SDK concurrency.
  f.put(routePath(uid,relativePath),{protocolVersion:3,ownerId:uid,inboxId:'inbox1',sourcePath:relativePath});
  const event={id:'source1',data:{after:{...f.snapshot(root+relativePath),updateTime:f.snapshot(routePath(uid,relativePath)).updateTime}}};
  const matched=await dispatchCatalogSource({db:f.db,uid,event,relativePath,projectCatalog});
  assert.equal(matched.deferred,true);assert.equal(f.get(c.state).revision,0);
  const worker=createPublicationInboxWorker({db:f.db,FieldValue,logger,now:()=>now,
    projectCatalog:async input=>{await projectCatalog(input);throw new Error('simulated lost response');}});
  assert.equal((await worker.process(uid,'inbox1')).status,'COMPLETED');
  assert.equal(f.get(path).projectionSequence,1);assert.equal(f.get(c.state).revision,1);
  f.put(root+relativePath,{...f.material,title:'New edit'});
  const later={id:'source2',data:{after:f.snapshot(root+relativePath)}};
  await dispatchCatalogSource({db:f.db,uid,event:later,relativePath,projectCatalog});
  assert.equal(f.catalog().materials[0].displayName,'New edit');
  assert.equal(f.get(c.state).revision,2);
  assert.equal((await worker.recoverDue(uid)).length,0);
});
test('publication retry capped; failed requeue fenced; malformed payload not projected',async()=>{
  const f=fixture();let now=1000,calls=0;
  const worker=createPublicationInboxWorker({db:f.db,FieldValue,logger,now:()=>now,projectCatalog:async()=>{calls++;throw new Error('unavailable');}});
  const path=inboxPath(uid,'inbox1');f.put(path,inbox);
  for(let i=1;i<=5;i++){await worker.process(uid,'inbox1');now+=200000;}
  assert.equal(calls,5);assert.equal(f.get(path).status,'FAILED');
  await assert.rejects(worker.requeueFailed(uid,'inbox1',4),/CAS/);
  await worker.requeueFailed(uid,'inbox1',5);assert.equal(f.get(path).status,'PENDING');
  f.put(path,{...inbox,sourcePaths:['materials/foreign']});
  assert.equal((await worker.process(uid,'inbox1')).status,'FAILED');assert.equal(calls,5);
});
test('durable ordinary source failure defers redelivery and lease recovery atomically replaces receipt',async()=>{
  const f=fixture(),project=createV3ProgressProjector({...f,FieldValue,logger});
  let now=1000,fail=true;
  const recovery=createSourceRecovery({db:f.db,FieldValue,logger,now:()=>now,operations:{progress:async({uid,eventId,task,sourceRecoveryToken})=>{
    if(fail)throw new Error('temporary');
    return project({id:eventId,params:{uid,materialId:task.id}},sourceRecoveryToken);
  }}});
  const id='source-progress',ref=p.receipt(id);
  f.put(root+'progress/lesson',{revision:1,checkpoint:{ownerId:uid,materialId:'lesson',positionMs:20}});
  assert.equal((await recovery.run(uid,'progress',id,{id:'lesson'})).status,'RETRYABLE');
  fail=false;
  assert.equal((await recovery.run(uid,'progress',id,{id:'lesson'})).deferred,true);
  assert.equal(f.get(p.state).revision,0);
  now+=2000;
  assert.equal((await recovery.recoverDue(uid,'progress'))[0].status,'COMPLETED');
  assert.equal(f.get(p.state).revision,1);assert.equal(f.get(ref).kind,undefined);
});
test('backfill deterministic and inactive; invalid source ownership and dangling placement refused',async()=>{
  const f=fixture(),rows=[
    {path:'libraryChanges/folderName_root',fields:change('folderName','root','英文學習')},
    {path:'materials/lesson',fields:f.material},
    {path:'libraryChanges/materialFolders_lesson',fields:change('materialFolders','lesson','["root"]')},
    {path:'wordBank/example',fields:word},
    {path:'progress/lesson',fields:{revision:1,checkpoint:{ownerId:uid,materialId:'lesson',positionMs:7}}}
  ];
  const args={uid,generations:{catalog:4,progress:5,wordBank:6},sourceRows:rows,wordBaselineId:'f'.repeat(32)};
  const a=await buildV3Backfill(args),b=await buildV3Backfill({...args,sourceRows:[...rows].reverse()});
  assert.deepEqual(a,b);assert.ok(Object.values(a.states).every(s=>!s.ready));
  assert.equal(a.counts.materials,1);assert.equal(a.counts.words,1);assert.equal(a.counts.progress,1);
  assert.ok(!a.documents.some(d=>d.path.endsWith('/manifest')));
  await assert.rejects(buildV3Backfill({...args,sourceRows:rows.slice(1)}),/placement/);
  await assert.rejects(buildV3Backfill({...args,sourceRows:[...rows,rows[0]]}),/duplicate/);
});
test('immutable word baseline deterministic and tampered chunks refused',()=>{
  const args={uid,syncGeneration:3,revision:0,words:[{id:'example',fields:word}],contexts:[],baselineId:'f'.repeat(32)};
  const a=buildBaseline(args);assert.deepEqual(a,buildBaseline(args));
  assert.equal(readEntries(uid,a.manifest,a.chunks).size,1);
  const corrupt=structuredClone(a.chunks);corrupt[0].entries[0].record.revision++;
  assert.throws(()=>readEntries(uid,a.manifest,corrupt),/integrity/);
});
test('Explorer atomic V3 change and pending source protection',async()=>{
  const f=fixture(),projectCatalog=createV3CatalogProjector({...f,FieldValue,logger});
  f.put(c.manifest,{protocolVersion:3,status:'ACTIVE'});
  f.put(root+'libraryChanges/folderName_root',change('folderName','root','英文學習'));
  f.put(root+'materials/lesson',f.material);
  f.put(root+'libraryChanges/materialFolders_lesson',change('materialFolders','lesson','["root"]'));
  await projectCatalog({uid,eventId:'initial',targets:[{scope:'folders',id:'root'},{scope:'materials',id:'lesson'}]});
  const apply=()=>f.db.runTransaction(async tx=>{
    const view=await readExplorerCatalogV3({db:f.db,tx,uid});
    return commitExplorerCatalogV3({db:f.db,tx,FieldValue,uid,view,
      writes:[[f.db.doc(root+'libraryChanges/materialTitle_lesson'),change('materialTitle','lesson','Explorer',2)]]});
  });
  assert.equal(await apply(),3);assert.equal(f.catalog().materials[0].displayName,'Explorer');
  assert.equal(f.get(root+'libraryChanges/materialTitle_lesson').value,'Explorer');
  assert.equal(f.get(p.state).revision,0);
  f.put(root+'libraryChanges/materialTitle_lesson',change('materialTitle','lesson','Pending',3));
  f.clear();await assert.rejects(apply(),/source changed/);assert.equal(f.writes.length,0);
});

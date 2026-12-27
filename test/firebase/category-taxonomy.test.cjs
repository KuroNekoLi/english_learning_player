"use strict";
const test=require("node:test"),assert=require("node:assert/strict");
const {pathFor,buildSnapshot,readSnapshot,updateSnapshot,createCategoryChangeHandler,planSnapshotUpdate,bootstrapCategorySnapshotFixture,previewCategoryBootstrap}=require("../../firebase-functions/src/explorer/category-taxonomy.cjs");
const {activateProductionCategorySnapshot}=require("../../tool/migrations/sync_v3/category-taxonomy-activation.cjs");
const uid="owner-fixture",rootId="root";
const change=(field,entityId,value,revision=1,opId="a".repeat(36),ownerId=uid)=>({ownerId,schemaVersion:1,field,entityId,value,revision,opId});
const rootChange=change("folderName",rootId,"英文學習");
const source=c=>"users/"+uid+"/libraryChanges/"+c.field+"_"+c.entityId;
class HttpsError extends Error{constructor(code,message){super(message);this.code=code;}}
class MemoryDb{
  constructor(){this.values=new Map();this.commits=[];this.projectId="demo-elp-taxonomy";}
  doc(path){return {path};}
  async runTransaction(fn){
    const writes=[];
    const tx={
      get:async ref=>{assert.equal(writes.length,0,"reads before writes");const value=this.values.get(ref.path);return {exists:value!==undefined,data:()=>structuredClone(value)};},
      set:(ref,data)=>writes.push([ref.path,structuredClone(data)]),
    };
    const result=await fn(tx);
    for(const [path,data] of writes)this.values.set(path,data);
    this.commits.push(writes);
    return result;
  }
}
const request=c=>({auth:{uid,token:{}},data:{change:c}});
test("snapshot wire format preserves tombstones and deterministic field order",()=>{
  const parent=change("folderParent","child","root"),deleted=change("folderDeleted","child","1");
  const s=buildSnapshot(uid,[deleted,rootChange,parent]);
  assert.equal(s.recordsJson,JSON.stringify([deleted,rootChange,parent]));
  assert.deepEqual(readSnapshot(uid,s),[deleted,rootChange,parent]);
  assert.equal(updateSnapshot(uid,s,[rootChange]),null);
  assert.equal(updateSnapshot(uid,s,[{...rootChange,value:"renamed",revision:2}]).revision,2);
  assert.throws(()=>buildSnapshot(uid,[rootChange,rootChange]),/DUPLICATE/);
  assert.throws(()=>buildSnapshot(uid,[{...rootChange,ownerId:"foreign"}]),/INVALID/);
  assert.throws(()=>readSnapshot(uid,{...s,recordsJson:"[] "}),/NONCANONICAL/);
});
test("owner callable atomically maintains source and snapshot, handles idempotence and stale writes",async()=>{
  const db=new MemoryDb();
  db.values.set(source(rootChange),rootChange);
  db.values.set(pathFor(uid),buildSnapshot(uid,[rootChange]));
  const handler=createCategoryChangeHandler({db,HttpsError});
  const child=change("folderName","child","New folder");
  assert.deepEqual(await handler(request(child)),{canonical:child});
  assert.deepEqual(db.commits.at(-1).map(w=>w[0]),[source(child),pathFor(uid)]);
  assert.equal(db.values.get(pathFor(uid)).revision,2);
  await handler(request(child));assert.equal(db.commits.at(-1).length,0);
  const rename={...child,value:"Renamed",revision:2};
  await handler(request(rename));
  assert.deepEqual(await handler(request(child)),{canonical:rename});
  assert.equal(db.values.get(pathFor(uid)).revision,3);
  await assert.rejects(handler({auth:null,data:{change:child}}),e=>e.code==="unauthenticated");
  await assert.rejects(handler({auth:{uid,token:{elpReadOnlyOwnerUid:"foreign"}},data:{change:child}}),e=>e.code==="permission-denied");
  await assert.rejects(handler(request({...child,ownerId:"foreign"})),e=>e.code==="invalid-argument");
  db.values.set(source(child),{...rename,value:"bypass"});
  await assert.rejects(handler(request({...rename,revision:3})),e=>e.code==="failed-precondition");
  assert.equal(db.values.get(pathFor(uid)).revision,3);
});
test("pre-activation callable never creates an incomplete snapshot",async()=>{
  const db=new MemoryDb(),handler=createCategoryChangeHandler({db,HttpsError});
  await handler(request(rootChange));
  assert.equal(db.values.has(pathFor(uid)),false);
  assert.deepEqual(db.values.get(source(rootChange)),rootChange);
});
test("Sites planner reads only on folder changes and rejects canonical drift",async()=>{
  const db=new MemoryDb();
  db.values.set(pathFor(uid),buildSnapshot(uid,[rootChange]));
  db.values.set(source(rootChange),rootChange);
  const result=await planSnapshotUpdate({db,uid,tx:{get:async()=>{throw Error("unexpected read");}},changes:[]});
  assert.equal(result,null);
  const child=change("folderName","child","New folder");
  await db.runTransaction(async tx=>{
    const plan=await planSnapshotUpdate({db,tx,uid,changes:[child]});
    tx.set(db.doc(source(child)),child);tx.set(plan.ref,plan.next);
  });
  assert.equal(db.values.get(pathFor(uid)).revision,2);
  db.values.set(source(child),{...child,value:"out-of-band"});
  await assert.rejects(db.runTransaction(tx=>planSnapshotUpdate({db,tx,uid,changes:[{...child,revision:2}]})),/MISMATCH/);
});
test("bootstrap rejects a non-emulator database",async()=>{
  await assert.rejects(bootstrapCategorySnapshotFixture({db:{projectId:"english-learning-player-auth"},uid}),/EMULATOR_ONLY/);
});

test("production category bootstrap rejects demo DB or missing reviewed hashes",async()=>{
  await assert.rejects(activateProductionCategorySnapshot({db:{projectId:"demo-elp-category-taxonomy"}}),/Incorrect production database/);
  await assert.rejects(activateProductionCategorySnapshot({db:{projectId:"english-learning-player-auth"}}),/Reviewed category plan and gate hashes/);
});
test("preview returns only a bound digest and counts, rejects broken hierarchy or existing snapshot",async()=>{
  const prefix="users/"+uid+"/",docs=new Map([
    [prefix+"syncV3/manifest",{protocolVersion:3,status:"ACTIVE"}],
    [prefix+"syncV3/catalogState",{protocolVersion:3,domain:"catalog",ready:true}],
  ]);
  let changes=[rootChange,change("folderName","child","News"),change("folderParent","child","root")];
  const db={doc:path=>({path}),collection:path=>({path,where:()=>({limit:()=>({query:true})})}),
    runTransaction:async(fn,opts)=>{
      assert.deepEqual(opts,{readOnly:true});
      return fn({get:async ref=>ref.query?{docs:changes.map(c=>({id:c.field+"_"+c.entityId,data:()=>c}))}:{exists:docs.has(ref.path),data:()=>docs.get(ref.path)}});
    }};
  const first=await previewCategoryBootstrap({db,uid});
  assert.equal(first.proof.records,3);assert.equal(first.proof.activeFolders,2);assert.match(first.planHash,/^[a-f0-9]{64}$/);
  assert.equal(JSON.stringify(first).includes("News"),false);
  changes[1]={...changes[1],value:"Renamed",revision:2};
  assert.notEqual((await previewCategoryBootstrap({db,uid})).planHash,first.planHash);
  changes[2]={...changes[2],value:"missing"};
  await assert.rejects(previewCategoryBootstrap({db,uid}),/CATEGORY_HIERARCHY_INVALID/);
  docs.set(pathFor(uid),{status:"ACTIVE"});
  await assert.rejects(previewCategoryBootstrap({db,uid}),/CATEGORY_ALREADY_ACTIVE/);
});

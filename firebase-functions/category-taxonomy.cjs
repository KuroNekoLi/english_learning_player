"use strict";
const {isReadOnlyLogin}=require("./access.cjs");
const {hash}=require("./sync-v3-migration-preparation.cjs");
const FIELDS=new Set(["folderName","folderParent","folderDeleted"]);
const ID=/^[A-Za-z0-9_-]{1,128}$/;
const MAX_BYTES=700*1024,MAX_RECORDS=3000;
const pathFor=uid=>"users/"+uid+"/syncV3/categoryTaxonomy";
const keyOf=c=>c.field+"_"+c.entityId;
function validateChange(uid,c){
  if(!c||typeof c!=="object"||Object.keys(c).sort().join(",")!=="entityId,field,opId,ownerId,revision,schemaVersion,value"||
    c.ownerId!==uid||c.schemaVersion!==1||!FIELDS.has(c.field)||typeof c.entityId!=="string"||!ID.test(c.entityId)||
    !Number.isSafeInteger(c.revision)||c.revision<1||typeof c.opId!=="string"||!/^[a-f0-9-]{36}$/.test(c.opId)||typeof c.value!=="string"||
    !(c.field==="folderName"?c.value.trim()&&[...c.value].length<=80:c.field==="folderParent"?
      (c.value===""||ID.test(c.value))&&c.value!==c.entityId:c.value==="1"))throw new Error("CATEGORY_CHANGE_INVALID");
  return {ownerId:uid,schemaVersion:1,field:c.field,entityId:c.entityId,value:c.value,revision:c.revision,opId:c.opId};
}
function buildSnapshot(uid,changes,revision=1){
  if(!Number.isSafeInteger(revision)||revision<1||!Array.isArray(changes)||changes.length>MAX_RECORDS)throw new Error("CATEGORY_SNAPSHOT_INVALID");
  const rows=changes.map(c=>validateChange(uid,c)).sort((a,b)=>keyOf(a)<keyOf(b)?-1:keyOf(a)>keyOf(b)?1:0);
  if(new Set(rows.map(keyOf)).size!==rows.length)throw new Error("CATEGORY_SNAPSHOT_DUPLICATE");
  const recordsJson=JSON.stringify(rows);
  if(Buffer.byteLength(recordsJson,"utf8")>MAX_BYTES)throw new Error("CATEGORY_SNAPSHOT_TOO_LARGE");
  return {schemaVersion:1,ownerId:uid,status:"ACTIVE",revision,recordsJson};
}
function readSnapshot(uid,s){
  if(!s||s.schemaVersion!==1||s.ownerId!==uid||s.status!=="ACTIVE"||typeof s.recordsJson!=="string"||Buffer.byteLength(s.recordsJson,"utf8")>MAX_BYTES)
    throw new Error("CATEGORY_SNAPSHOT_INVALID");
  const canonical=buildSnapshot(uid,JSON.parse(s.recordsJson),s.revision);
  if(canonical.recordsJson!==s.recordsJson)throw new Error("CATEGORY_SNAPSHOT_NONCANONICAL");
  return JSON.parse(canonical.recordsJson);
}
function updateSnapshot(uid,s,changes){
  const rows=new Map(readSnapshot(uid,s).map(c=>[keyOf(c),c]));
  for(const c of changes){const next=validateChange(uid,c);rows.set(keyOf(next),next);}
  const next=buildSnapshot(uid,[...rows.values()],s.revision);
  return next.recordsJson===s.recordsJson?null:buildSnapshot(uid,[...rows.values()],s.revision+1);
}
// All reads happen before the caller starts writing. Absence means staged
// compatibility mode; never bootstrap from a partial set of mutations.
async function planSnapshotUpdate({db,tx,uid,changes}){
  if(!changes.length)return null;
  const ref=db.doc(pathFor(uid)),doc=await tx.get(ref);
  if(!doc.exists)return null;
  const rows=new Map(readSnapshot(uid,doc.data()).map(c=>[keyOf(c),c]));
  if(new Set(changes.map(keyOf)).size!==changes.length)throw new Error("CATEGORY_CHANGE_DUPLICATE");
  for(const raw of changes){
    const c=validateChange(uid,raw),prior=await tx.get(db.doc("users/"+uid+"/libraryChanges/"+keyOf(c)));
    const old=prior.exists?validateChange(uid,prior.data()):null;
    if(JSON.stringify(rows.get(keyOf(c))??null)!==JSON.stringify(old))throw new Error("CATEGORY_SOURCE_SNAPSHOT_MISMATCH");
  }
  const next=updateSnapshot(uid,doc.data(),changes);
  return next?{ref,next}:null;
}
function compareVersion(a,b){return a.revision-b.revision||(a.opId<b.opId?-1:a.opId>b.opId?1:0);}
function createCategoryChangeHandler({db,HttpsError}){
  return async request=>{
    const uid=request.auth?.uid;
    if(!uid)throw new HttpsError("unauthenticated","Sign in to sync categories.");
    if(isReadOnlyLogin(request.auth.token))throw new HttpsError("permission-denied","Read-only account.");
    let change;
    try{change=validateChange(uid,request.data?.change);}catch{throw new HttpsError("invalid-argument","Invalid category change.");}
    return db.runTransaction(async tx=>{
      const ref=db.doc("users/"+uid+"/libraryChanges/"+keyOf(change)),snapshotRef=db.doc(pathFor(uid));
      const [prior,snapshot]=await Promise.all([tx.get(ref),tx.get(snapshotRef)]);
      const old=prior.exists?validateChange(uid,prior.data()):null;
      if(snapshot.exists){
        const recorded=readSnapshot(uid,snapshot.data()).find(c=>keyOf(c)===keyOf(change))??null;
        if(JSON.stringify(recorded)!==JSON.stringify(old))throw new HttpsError("failed-precondition","Category source/snapshot mismatch.");
      }
      if(old&&compareVersion(old,change)>=0)return {canonical:old};
      const next=snapshot.exists?updateSnapshot(uid,snapshot.data(),[change]):null;
      tx.set(ref,change);
      if(next)tx.set(snapshotRef,next);
      return {canonical:change};
    },{maxAttempts:3});
  };
}
// A single complete source query is needed for initial bootstrap, not for
// publication. This entry point is deliberately emulator-only until cutover
// evidence verifies all Admin writers and old-client fencing.
async function bootstrapCategorySnapshotFixture({db,uid}){
  if(!process.env.FIRESTORE_EMULATOR_HOST||!String(db.projectId).startsWith("demo-"))throw new Error("CATEGORY_BOOTSTRAP_EMULATOR_ONLY");
  return db.runTransaction(async tx=>{
    const ref=db.doc(pathFor(uid)),existing=await tx.get(ref);
    if(existing.exists)throw new Error("CATEGORY_ALREADY_ACTIVE");
    const query=db.collection("users/"+uid+"/libraryChanges").where("field","in",[...FIELDS]).limit(MAX_RECORDS+1);
    const result=await tx.get(query);
    const changes=result.docs.map(d=>{const c=validateChange(uid,d.data());if(d.id!==keyOf(c))throw new Error("CATEGORY_SOURCE_ID_INVALID");return c;});
    const next=buildSnapshot(uid,changes);
    tx.create(ref,next);
    return {revision:next.revision,records:changes.length};
  },{maxAttempts:3});
}
async function readBootstrapPlan({db,tx,uid}){
  if(typeof uid!=="string"||!ID.test(uid))throw new Error("CATEGORY_OWNER_INVALID");
  const ref=db.doc(pathFor(uid));
  const [existing,manifest,state]=await Promise.all([tx.get(ref),tx.get(db.doc("users/"+uid+"/syncV3/manifest")),tx.get(db.doc("users/"+uid+"/syncV3/catalogState"))]);
  if(existing.exists)throw new Error("CATEGORY_ALREADY_ACTIVE");
  if(manifest.data()?.protocolVersion!==3||manifest.data()?.status!=="ACTIVE"||state.data()?.ready!==true||state.data()?.protocolVersion!==3||state.data()?.domain!=="catalog")
    throw new Error("CATEGORY_CATALOG_NOT_READY");
  const result=await tx.get(db.collection("users/"+uid+"/libraryChanges").where("field","in",[...FIELDS]).limit(MAX_RECORDS+1));
  const changes=result.docs.map(d=>{const c=validateChange(uid,d.data());if(d.id!==keyOf(c))throw new Error("CATEGORY_SOURCE_ID_INVALID");return c;});
  const next=buildSnapshot(uid,changes);
  const rows=readSnapshot(uid,next),deleted=new Set(rows.filter(c=>c.field==="folderDeleted").map(c=>c.entityId));
  const names=new Map(rows.filter(c=>c.field==="folderName"&&!deleted.has(c.entityId)).map(c=>[c.entityId,c.value]));
  const parents=new Map(rows.filter(c=>c.field==="folderParent").map(c=>[c.entityId,c.value]));
  const roots=[...names].filter(([id])=>!parents.get(id));
  if(roots.length!==1||roots[0][1]!=="英文學習")throw new Error("CATEGORY_ROOT_INVALID");
  for(const id of names.keys()){
    const seen=new Set([id]);let cursor=parents.get(id);
    while(cursor){if(seen.has(cursor)||!names.has(cursor))throw new Error("CATEGORY_HIERARCHY_INVALID");seen.add(cursor);cursor=parents.get(cursor);}
  }
  const proof={records:rows.length,activeFolders:names.size,deletedFolders:deleted.size,bytes:Buffer.byteLength(next.recordsJson,"utf8"),snapshotHash:hash(next)};
  return {ref,next,proof,planHash:hash({uid,next})};
}
async function previewCategoryBootstrap({db,uid}){
  return db.runTransaction(async tx=>{const {proof,planHash}=await readBootstrapPlan({db,tx,uid});return {proof,planHash};},{readOnly:true});
}
// No bypass via fixture arguments: live provider freeze verification is required
// both before and immediately prior to the one create-only commit.
async function activateProductionCategorySnapshot({db,repoRoot,coordinatorHost,identityFile,evidence,expectedPlanHash,expectedGateHash}){
  const {PROJECT,verifyProductionGate}=require("./sync-v3-production-gate.cjs");
  if(db.projectId!==PROJECT||process.env.FIRESTORE_EMULATOR_HOST||process.env.FIREBASE_STORAGE_EMULATOR_HOST)throw new Error("Incorrect production database.");
  if(!/^[a-f0-9]{64}$/.test(expectedPlanHash??"")||!/^[a-f0-9]{64}$/.test(expectedGateHash??""))throw new Error("Reviewed category plan and gate hashes required.");
  const opts={repoRoot,coordinatorHost,identityFile,evidence,categoryCutover:true};
  const gate=await verifyProductionGate(opts);
  if(!gate.ok||gate.binding!==expectedGateHash)throw new Error("Production category freeze gate rejected.");
  return db.runTransaction(async tx=>{
    const plan=await readBootstrapPlan({db,tx,uid:gate.uid});
    if(plan.planHash!==expectedPlanHash)throw new Error("Production category plan changed.");
    const fresh=await verifyProductionGate(opts);
    if(!fresh.ok||fresh.binding!==expectedGateHash||fresh.uid!==gate.uid)throw new Error("Production category authority changed.");
    tx.create(plan.ref,plan.next);
    return {status:"CATEGORY_ACTIVATED_FROZEN",planHash:plan.planHash,...plan.proof};
  },{maxAttempts:1});
}
module.exports={pathFor,validateChange,buildSnapshot,readSnapshot,updateSnapshot,planSnapshotUpdate,createCategoryChangeHandler,bootstrapCategorySnapshotFixture,previewCategoryBootstrap,activateProductionCategorySnapshot};

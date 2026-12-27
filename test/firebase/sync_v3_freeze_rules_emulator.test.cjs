'use strict';
const {test}=require('node:test');
const assert=require('node:assert/strict');
const {readFileSync}=require('node:fs');
const {join}=require('node:path');
const {freezeRules}=require('../../tool/migrations/sync_v3/sync-v3-freeze-rules.cjs');
test('temporary freeze denies client Firestore and Storage writes, preserves owner reads',{skip:!process.env.FIRESTORE_EMULATOR_HOST||!process.env.FIREBASE_STORAGE_EMULATOR_HOST},async()=>{
  const {initializeTestEnvironment,assertSucceeds,assertFails}=require('@firebase/rules-unit-testing');
  const {doc,setDoc,getDoc,deleteDoc}=require('firebase/firestore');
  const {ref,uploadBytes,getBytes,deleteObject}=require('firebase/storage');
  const [host,port]=process.env.FIRESTORE_EMULATOR_HOST.split(':');
  const [sh,sp]=process.env.FIREBASE_STORAGE_EMULATOR_HOST.split(':');
  assert.ok(['localhost','127.0.0.1'].includes(host)&&['localhost','127.0.0.1'].includes(sh));
  const original={firestore:readFileSync(join(__dirname,'../../firestore.rules'),'utf8'),storage:readFileSync(join(__dirname,'../../storage.rules'),'utf8')};
  const frozen=freezeRules(original);
  const config=rules=>({projectId:'demo-elp-wp37',firestore:{host,port:Number(port),rules:rules.firestore},storage:{host:sh,port:Number(sp),rules:rules.storage}});
  const uid='freeze-fixture',sha='a'.repeat(64),assetId='asset-001',path='users/'+uid+'/assets/'+assetId+'/'+sha;
  const fields={schemaVersion:1,ownerId:uid,assetId,sha256:sha,byteLength:4,mediaType:'audio/mpeg',storagePath:path,opId:'op-001',payloadHash:'b'.repeat(64)};
  const metadata={contentType:'audio/mpeg',customMetadata:{ownerId:uid,assetId,sha256:sha,opId:'op-001',payloadHash:'b'.repeat(64)}};
  const open=await initializeTestEnvironment(config(original));
  try{
    const owner=open.authenticatedContext(uid);
    await assertSucceeds(setDoc(doc(owner.firestore(),'users/'+uid+'/mediaAssets/'+assetId),fields));
    await assertSucceeds(uploadBytes(ref(owner.storage(),path),new Uint8Array([1,2,3,4]),metadata));
  }finally{await open.cleanup();}
  const locked=await initializeTestEnvironment(config(frozen));
  try{
    const owner=locked.authenticatedContext(uid),d=doc(owner.firestore(),'users/'+uid+'/mediaAssets/'+assetId),blob=ref(owner.storage(),path);
    await assertSucceeds(getDoc(d));await assertSucceeds(getBytes(blob));
    await assertFails(setDoc(d,fields));await assertFails(deleteDoc(d));
    await assertFails(uploadBytes(blob,new Uint8Array([1,2,3,4]),metadata));await assertFails(deleteObject(blob));
    const newId='asset-002',newPath='users/'+uid+'/assets/'+newId+'/'+sha;
    await assertFails(setDoc(doc(owner.firestore(),'users/'+uid+'/mediaAssets/'+newId),{...fields,assetId:newId,storagePath:newPath}));
    await assertFails(uploadBytes(ref(owner.storage(),newPath),new Uint8Array([1,2,3,4]),{...metadata,customMetadata:{...metadata.customMetadata,assetId:newId}}));
    // Admin bypass is explicit: the rules cannot be called a complete writer freeze.
    await locked.withSecurityRulesDisabled(async admin=>assertSucceeds(setDoc(doc(admin.firestore(),'users/'+uid+'/adminFixture/write'),{allowed:true})));
  }finally{
    await locked.cleanup();
    const restored=await initializeTestEnvironment(config(original));await restored.cleanup();
  }
});

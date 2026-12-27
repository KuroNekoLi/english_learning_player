"use strict";
const {test}=require("node:test"),assert=require("node:assert/strict");
const {readFileSync}=require("node:fs"),{join}=require("node:path");
const {pathToFileURL}=require("node:url");
const {initializeTestEnvironment,assertSucceeds,assertFails}=require("@firebase/rules-unit-testing");
const {doc,setDoc,getDoc}=require("firebase/firestore");
const adminRequire=require("node:module").createRequire(join(__dirname,"../../firebase-functions/package.json"));
const {initializeApp,deleteApp}=adminRequire("firebase-admin/app");
const {getFirestore}=adminRequire("firebase-admin/firestore");
const {bootstrapCategorySnapshotFixture,buildSnapshot,createCategoryChangeHandler,readSnapshot,pathFor}=require("../../firebase-functions/src/explorer/category-taxonomy.cjs");

test(process.env.ELP_PUBLISHER_TEST_MODULE?"atomic taxonomy with real Publisher REST transaction":"atomic taxonomy activation fences old clients and maintains source through callable",{skip:!process.env.FIRESTORE_EMULATOR_HOST},async()=>{
  const [host,port]=process.env.FIRESTORE_EMULATOR_HOST.split(":");
  assert.ok(["localhost","127.0.0.1"].includes(host));
  const projectId="demo-elp-category-taxonomy",uid="taxonomy-owner";
  const rules=readFileSync(join(__dirname,"../../firestore.rules"),"utf8");
  const env=await initializeTestEnvironment({projectId,firestore:{host,port:Number(port),rules}});
  const app=initializeApp({projectId},"category-taxonomy-emulator");
  const db=getFirestore(app);
  const change=(field,id,value,revision=1)=>({ownerId:uid,schemaVersion:1,field,entityId:id,value,revision,opId:"a".repeat(36)});
  const src=c=>"users/"+uid+"/libraryChanges/"+c.field+"_"+c.entityId;
  const root=change("folderName","root","英文學習");
  const child=change("folderName","child","News");
  const parent=change("folderParent","child","root");
  const owner=env.authenticatedContext(uid).firestore();
  const snapshot=pathFor(uid);
  class HttpsError extends Error{constructor(code,message){super(message);this.code=code;}}
  const handler=createCategoryChangeHandler({db,HttpsError});
  const req=c=>({auth:{uid,token:{}},data:{change:c}});
  try{
    await assertSucceeds(setDoc(doc(owner,src(root)),root));
    await assertSucceeds(setDoc(doc(owner,src(child)),child));
    await assertSucceeds(setDoc(doc(owner,src(parent)),parent));
    const result=await bootstrapCategorySnapshotFixture({db,uid});
    assert.equal(result.records,3);
    const current=(await db.doc(snapshot).get()).data();
    assert.deepEqual(current,buildSnapshot(uid,[root,child,parent]));
    await assertSucceeds(getDoc(doc(owner,snapshot)));
    await assertFails(getDoc(doc(env.authenticatedContext("foreign").firestore(),snapshot)));
    await assertFails(setDoc(doc(owner,snapshot),current));
    const renamed={...child,value:"Updated",revision:2};
    await assertFails(setDoc(doc(owner,src(renamed)),renamed));
    const material=change("materialTitle","lesson","Lesson");
    await assertSucceeds(setDoc(doc(owner,src(material)),material));
    await handler(req(renamed));
    const updated=(await db.doc(snapshot).get()).data();
    assert.equal(updated.revision,2);
    assert.equal((await db.doc(src(renamed)).get()).data().value,"Updated");
    assert.equal(readSnapshot(uid,updated).find(c=>c.entityId==="child"&&c.field==="folderName").value,"Updated");
    // Optional cross-repository test uses the actual compiled Publisher client,
    // never a production endpoint.
    const modulePath=process.env.ELP_PUBLISHER_TEST_MODULE;
    if(modulePath){
      const {FirebaseOwnerClient,bbcCategoryTaxonomy}=await import(pathToFileURL(modulePath).href);
      const client=new FirebaseOwnerClient({project:projectId,bucket:projectId+".appspot.com",uid,firestoreBase:"http://"+host+":"+port},"owner");
      const planned=await client.readCategorySnapshot(uid);
      assert.equal(planned.revision,2);
      assert.deepEqual(bbcCategoryTaxonomy(planned.rows,uid).categories,["Updated"]);
      const dest={id:"child",name:"Updated",rootId:"root"};
      const target=["users",uid,"testPublication","ordinary"];
      await client.commitCategoryFenced(uid,planned,[{path:target,fields:{ok:true},previous:null}],dest);
      assert.equal((await db.doc(target.join("/")).get()).data().ok,true);
      const unchanged=await client.readCategorySnapshot(uid);
      assert.equal(unchanged.doc.updateTime,planned.doc.updateTime);
      await handler(req({...renamed,value:"Changed again",revision:3}));
      await assert.rejects(client.commitCategoryFenced(uid,planned,[{path:["users",uid,"testPublication","stale"],fields:{ok:true},previous:null}],dest),/CATEGORY_SNAPSHOT_CHANGED/);
      assert.equal((await db.doc("users/"+uid+"/testPublication/stale").get()).exists,false);
      const provisionBase=await client.readCategorySnapshot(uid);
      const newName=change("folderName","new","New"),newParent=change("folderParent","new","root");
      const writes=[newName,newParent].map(c=>({path:src(c).split("/"),fields:c,previous:null}));
      await client.commitCategoryFenced(uid,provisionBase,writes,{id:"new",name:"New",rootId:"root",provision:true});
      const provisioned=await client.readCategorySnapshot(uid);
      assert.equal(provisioned.revision,4);
      assert.ok(bbcCategoryTaxonomy(provisioned.rows,uid).categories.includes("New"));
      assert.equal((await db.doc(src(newName)).get()).data().value,"New");
      assert.equal(client.readBudget().category_query_attempts,0);
    }
  }finally{await db.terminate();await deleteApp(app);await env.cleanup();}
});

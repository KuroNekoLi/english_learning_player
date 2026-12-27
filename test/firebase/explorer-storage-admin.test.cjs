'use strict';
const test=require('node:test'),assert=require('node:assert/strict');
const {createExplorerStorageAdmin}=require('../../firebase-functions/src/explorer/explorer-storage-admin.cjs');
test('Storage cleanup requires owner, deleted material, no references and unchanged generation',async()=>{
 const root='users/owner/',path=root+'subtitles/mat/'+'a'.repeat(64);
 let referenced=false,live=false,deleted=false,marked=true,generation='123';
 const empty=()=>({docs:[]});
 const db={
  doc:p=>({get:async()=>p.endsWith('/snapshots/catalog')?{exists:true,data:()=>({materials:live?[{id:'mat'}]:[]})}:p.includes('/libraryChanges/')?{exists:marked,data:()=>({value:'1'})}:{exists:live}}),
  collection:p=>({get:async()=>referenced&&p.endsWith('/materials')?{docs:[{get:()=>path,ref:{path:'ref'}}]}:empty()}),
  collectionGroup:()=>({where:()=>({get:async()=>empty()})})
 };
 const bucket={file:(p,options)=>({getMetadata:async()=>[{generation,size:'12'}],delete:async()=>{assert.equal(p,path);assert.equal(options.preconditionOpts.ifGenerationMatch,generation);deleted=true;}})};
 const HttpsError=class extends Error{constructor(code,message){super(message);this.code=code;}};
 const handler=createExplorerStorageAdmin({db,bucket,HttpsError,ownerUid:()=> 'owner'});
 const call=(data,uid='owner')=>handler({auth:{uid,token:{firebase:{sign_in_provider:'google.com'}}},data});
 await assert.rejects(call({action:'inspect',path},'other'),e=>e.code==='permission-denied');
 await assert.rejects(call({action:'inspect',path:root+'assets/a/'+'a'.repeat(64)}),e=>e.code==='failed-precondition');
 live=true;await assert.rejects(call({action:'inspect',path}),e=>e.code==='failed-precondition');live=false;
 marked=false;await assert.rejects(call({action:'inspect',path}),e=>e.code==='failed-precondition');marked=true;
 referenced=true;await assert.rejects(call({action:'inspect',path}),e=>e.code==='failed-precondition');referenced=false;
 assert.equal((await call({action:'inspect',path})).generation,'123');
 generation='124';await assert.rejects(call({action:'delete',path,generation:'123'}),e=>e.code==='aborted');
 assert.equal(deleted,false);
 await call({action:'delete',path,generation:'124'});assert.equal(deleted,true);
});
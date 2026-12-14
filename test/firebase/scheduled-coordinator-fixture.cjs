'use strict';
const assert=require('node:assert/strict');
const {createRequire}=require('node:module');
const {randomBytes}=require('node:crypto');
const {once}=require('node:events');
const {join}=require('node:path');
const {pathToFileURL}=require('node:url');

async function openScheduledCoordinator({cp,dir,target,epoch}){
  const load=path=>import(pathToFileURL(join(cp,'dist',path)).href);
  const [{createCoordinatorServer},{localStagingRoot}]=await Promise.all([
    load('coordinator/server.js'),load('coordinator/local-staging.js')]);
  const Database=createRequire(pathToFileURL(join(cp,'package.json')))('better-sqlite3');
  const secret=()=>randomBytes(32).toString('base64url');
  const admin=secret(),publisher=secret(),reader=secret();
  const owner='fixture-publisher', databasePath=join(dir,'coordinator.sqlite3');
  let server,url,sequence=0,request=0;
  let lose=null,beforeBegin=null,beforeDecision=null,interruptProjection=false;
  const counters={reads:0,writes:0,commits:0,storageMetadata:0,storageDownloads:0};
  const transport=async (endpoint,init)=>{
    const path=endpoint.pathname;
    if(beforeBegin&&path.endsWith('documents:beginTransaction')){
      const update=beforeBegin;beforeBegin=null;
      await update();
    }
    const writes=path.endsWith('documents:commit')?JSON.parse(init.body).writes:[];
    if(beforeDecision&&writes.some(write=>write.update.name.includes('/scheduledPublicationDecisions/'))){
      const cancel=beforeDecision;beforeDecision=null;
      await cancel();
    }
    if(path.endsWith('documents:commit')){counters.commits++;counters.writes+=writes.length;}
    if(path.endsWith('documents:batchGet'))counters.reads+=JSON.parse(init.body).documents.length;
    if(init.method!=='POST'&&path.includes('/documents/'))counters.reads++;
    if(path.includes('/storage/v1/')&&init.method!=='POST'){
      if(endpoint.searchParams.get('alt')==='media')counters.storageDownloads++;
      else counters.storageMetadata++;
    }
    const response=await fetch(endpoint,init);
    if(lose&&response.ok&&writes.some(write=>write.update.name.includes('/'+lose+'/'))){
      lose=null;
      await response.text();
      throw Error('FIXTURE_ACK_LOST');
    }
    return response;
  };
  const start=async()=>{
    server=createCoordinatorServer({databasePath,artifactDirectory:join(dir,'coordinator-artifacts'),adminToken:admin,
      schedulerRoot:localStagingRoot(epoch,true),isolatedScheduledPublication:{target,
        publisher:{principal:owner,token:publisher},reader:{principal:'fixture-catalog-reader',token:reader},transport,
        beforeCreditProjection:()=>{
          if(interruptProjection){interruptProjection=false;throw Error('FIXTURE_PROJECTION_INTERRUPTED');}
        }}});
    server.listen(0,'127.0.0.1');
    await once(server,'listening');
    url='http://127.0.0.1:'+server.address().port;
  };
  const stop=async()=>{if(server?.listening){server.close();await once(server,'close');}};
  async function post(path,token,body,key,role,code){
    const response=await fetch(url+'/api/v1/'+path,{method:'POST',headers:{'content-type':'application/json',
      ...(role==='admin'?{'x-coordinator-admin-token':token}:{'x-coordinator-publisher-token':token}),
      ...(key?{'idempotency-key':key}:{})},body:JSON.stringify(body)});
    const result=await response.json();
    if(code){
      assert.equal(response.ok,false,JSON.stringify(result));
      assert.equal(result.error.code,code,JSON.stringify(result));
    }else assert.ok(response.ok,JSON.stringify(result));
    return result;
  }
  await start();
  const commandPath='admin/scheduled-publication/commands';
  const publicationPath=(publication,action)=>'publisher/publications/'+publication+'/'+action;
  return {owner,stop,
    async restart(){await stop();await start();},
    meter:()=>({...counters}),
    async measured(operation,run){
      const before={...counters},result=await run();
      console.info(JSON.stringify({event:'p425_operation_cost',operation,
        cost:Object.fromEntries(Object.keys(counters).map(key=>[key,counters[key]-before[key]]))}));
      return result;
    },
    loseACK:collection=>{lose=collection;},beforeCreditCAS:callback=>{beforeBegin=callback;},
    beforeDecisionCAS:callback=>{beforeDecision=callback;},
    interruptProjection:()=>{interruptProjection=true;},
    async command(input,{key='command-'+ ++request,expected=sequence,error}={}){
      const result=await post(commandPath,admin,{expectedSequence:expected,command:input},key,'admin',error);
      if(!error)sequence=Math.max(sequence,result.sequence);
      return result;
    },
    dispatch:(publication,fence,error)=>post(publicationPath(publication,'dispatch'),publisher,{fence},null,'publisher',error),
    observe:(publication,key)=>post(publicationPath(publication,'observe-catalog'),reader,{},key,'reader'),
    accept:(publication,observationId,error)=>post(publicationPath(publication,'accept-catalog'),reader,{observationId},null,'reader',error),
    closeout:publication=>post(publicationPath(publication,'closeout'),admin,{},null,'admin'),
    projection(publication){
      const db=new Database(databasePath,{readonly:true});
      try{return db.prepare("SELECT * FROM coordinator_catalog_credit_projection WHERE publication_id=?").all(publication);}
      finally{db.close();}
    }
  };
}
module.exports={openScheduledCoordinator};

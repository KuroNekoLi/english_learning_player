'use strict';
const {scheduledPointer}=require('./scheduled-publication-reader.cjs');
const {createHash,randomUUID}=require('node:crypto');
const {domainPaths,rootPrefix,MAX_ATTEMPTS}=require('./sync-v3-domain.cjs');
const {sourceTarget,uniqueTargets}=require('./sync-v3-catalog.cjs');
const ID=/^[A-Za-z0-9_-]{1,128}$/;
const HEX=/^[a-f0-9]{64}$/;
const hash=s=>createHash('sha256').update(s).digest('hex');
const LEASE_MS=120000,MAX_LOGICAL_ATTEMPTS=5,BACKOFF=[1000,5000,30000,120000];
const root=uid=>{domainPaths(uid,'catalog');return rootPrefix(uid);};
const inboxPath=(uid,id)=>{if(typeof id!=='string'||!ID.test(id))throw new TypeError('Invalid inbox identity.');return root(uid)+'publicationProjectionInbox/'+id;};
const routePath=(uid,path)=>root(uid)+'publicationProjectionRoutes/'+hash(path);
function validateInbox(uid,id,v){
  if(!v||v.protocolVersion!==3||v.ownerId!==uid||v.inboxId!==id||
    !ID.test(v.materialId??'')||!ID.test(v.publicationId??'')||
    !Number.isSafeInteger(v.publicationGeneration)||v.publicationGeneration<1||
    !HEX.test(v.payloadHash??'')||!Array.isArray(v.sourcePaths)||
    v.sourcePaths.length<1||v.sourcePaths.length>32||new Set(v.sourcePaths).size!==v.sourcePaths.length)
    throw new TypeError('Invalid publication inbox payload.');
  const targets=uniqueTargets(v.sourcePaths.map(path=>{
    if(typeof path!=='string')throw new TypeError('Invalid publication source.');
    const t=sourceTarget(path);
    if(t.scope==='standaloneSubtitles'||(t.scope==='materials'&&t.id!==v.materialId))throw new TypeError('Foreign publication target.');
    return t;
  }));
  if(!targets.some(t=>t.scope==='materials'&&t.id===v.materialId))throw new TypeError('Missing publication material target.');
  return targets;
}
function validateQueue(v){
  if(!['PENDING','PROCESSING','RETRYABLE','COMPLETED','FAILED'].includes(v.status)||
    !Number.isSafeInteger(v.attempts)||v.attempts<0||v.attempts>MAX_LOGICAL_ATTEMPTS||
    (!['FAILED','COMPLETED'].includes(v.status)&&!Number.isSafeInteger(v.dueAtMs)))
    throw new TypeError('Invalid publication queue state.');
}
function timeMatches(a,b){
  return !!a&&!!b&&Number.isSafeInteger(a.seconds)&&Number.isInteger(a.nanoseconds)&&
    a.seconds===b.seconds&&a.nanoseconds===b.nanoseconds;
}
function createPublicationInboxWorker({db,FieldValue,projectCatalog,now=Date.now,logger=console}){
  async function process(uid,id){
    const ref=db.doc(inboxPath(uid,id)),eventId='publication:'+id,receiptRef=db.doc(domainPaths(uid,'catalog').receipt(eventId));
    const leaseToken=randomUUID();
    const claim=await db.runTransaction(async tx=>{
      const doc=await tx.get(ref);
      if(!doc.exists)return {status:'MISSING'};
      const v=doc.data();validateQueue(v);
      if(['COMPLETED','FAILED'].includes(v.status)||v.dueAtMs>now())return {status:v.status};
      const pointer=await scheduledPointer(path=>tx.get(db.doc(path)),v,uid,v.materialId);
      if(pointer&&(pointer.publication!==v.publicationId||pointer.generation!==v.publicationGeneration))
        throw Error('SCHEDULED_PUBLICATION_UNVERIFIED');
      const receipt=await tx.get(receiptRef);
      if(receipt.exists){
        const q=receipt.data();
        if(q.kind==='source_failure'||q.eventIdHash!==hash(eventId)||!Number.isSafeInteger(q.sequence)||!Number.isSafeInteger(q.generation))throw new Error('Invalid publication receipt.');
        tx.update(ref,{status:'COMPLETED',dueAtMs:FieldValue.delete(),leaseToken:null,projectionSequence:q.sequence,projectionGeneration:q.generation,completedAt:FieldValue.serverTimestamp()});
        return {status:'COMPLETED',sequence:q.sequence};
      }
      let targets;
      try{targets=validateInbox(uid,id,v);}catch{
        tx.update(ref,{status:'FAILED',dueAtMs:FieldValue.delete(),leaseToken:null,errorCode:'invalid_payload'});return {status:'FAILED'};
      }
      if(v.attempts>=MAX_LOGICAL_ATTEMPTS){
        tx.update(ref,{status:'FAILED',dueAtMs:FieldValue.delete(),leaseToken:null,errorCode:'attempts_exhausted'});return {status:'FAILED'};
      }
      const attempts=v.attempts+1;
      tx.update(ref,{status:'PROCESSING',attempts,leaseToken,dueAtMs:now()+LEASE_MS});
      return {status:'CLAIMED',attempts,targets,publicationId:v.publicationId};
    },{maxAttempts:MAX_ATTEMPTS});
    if(claim.status!=='CLAIMED')return claim;
    let error=null,result=null;
    try{result=await projectCatalog({uid,eventId,targets:claim.targets,publicationId:claim.publicationId});}
    catch(e){error=e;}
    return db.runTransaction(async tx=>{
      const [doc,receipt]=await Promise.all([tx.get(ref),tx.get(receiptRef)]);
      if(!doc.exists||doc.data().leaseToken!==leaseToken||doc.data().status!=='PROCESSING')return {status:'LEASE_LOST'};
      const q=receipt.exists?receipt.data():null;
      if(q&&q.kind!=='source_failure'&&q.eventIdHash===hash(eventId)&&Number.isSafeInteger(q.sequence)&&Number.isSafeInteger(q.generation)){
        tx.update(ref,{status:'COMPLETED',dueAtMs:FieldValue.delete(),leaseToken:null,projectionSequence:q.sequence,projectionGeneration:q.generation,completedAt:FieldValue.serverTimestamp()});
        return {status:'COMPLETED',sequence:q.sequence};
      }
      const terminal=claim.attempts>=MAX_LOGICAL_ATTEMPTS||error instanceof TypeError;
      const status=terminal?'FAILED':'RETRYABLE';
      tx.update(ref,{status,leaseToken:null,dueAtMs:terminal?FieldValue.delete():now()+BACKOFF[claim.attempts-1],errorCode:terminal?'projection_failed':'projection_retry'});
      logger.info({domain:'catalog',operation:'publication_inbox',status,attempts:claim.attempts,receipt_missing:!!result});
      return {status};
    },{maxAttempts:MAX_ATTEMPTS});
  }
  async function recoverDue(uid,limit=20){
    if(!Number.isInteger(limit)||limit<1||limit>50)throw new TypeError('Invalid recovery limit.');
    const page=await db.collection(root(uid)+'publicationProjectionInbox').where('dueAtMs','<=',now()).orderBy('dueAtMs').limit(limit).get();
    const results=[];
    for(const doc of page.docs){
      try{results.push(await process(uid,doc.id));}catch{logger.info({domain:"catalog",operation:"publication_recovery",status:"failure"});results.push({status:"ERROR"});}
    }
    return results;
  }
  async function requeueFailed(uid,id,expectedAttempts){
    const ref=db.doc(inboxPath(uid,id));
    return db.runTransaction(async tx=>{
      const doc=await tx.get(ref),v=doc.data();
      if(!doc.exists||v.status!=='FAILED'||v.attempts!==expectedAttempts)throw new Error('Inbox requeue CAS failed.');
      validateInbox(uid,id,v);validateQueue(v);
      tx.update(ref,{status:'PENDING',attempts:0,dueAtMs:now(),leaseToken:null,errorCode:null});
      return {status:'PENDING'};
    },{maxAttempts:MAX_ATTEMPTS});
  }
  return {process,recoverDue,requeueFailed};
}
async function dispatchCatalogSource({db,uid,event,relativePath,projectCatalog}){
  const target=sourceTarget(relativePath),after=event.data?.after;
  // Only a route written atomically with this exact source document version
  // can suppress an individual trigger. A newer edit or delete cannot match.
  if(after?.exists&&after.updateTime){
    const route=await db.doc(routePath(uid,relativePath)).get();
    const v=route.data();
    if(route.exists&&v?.protocolVersion===3&&v.ownerId===uid&&v.sourcePath===relativePath&&ID.test(v.inboxId??'')&&timeMatches(route.updateTime,after.updateTime))
      return {deferred:true,inboxId:v.inboxId};
  }
  return projectCatalog({uid,eventId:'source:'+event.id,targets:[target]});
}
module.exports={inboxPath,routePath,validateInbox,dispatchCatalogSource,createPublicationInboxWorker,LEASE_MS,MAX_LOGICAL_ATTEMPTS};

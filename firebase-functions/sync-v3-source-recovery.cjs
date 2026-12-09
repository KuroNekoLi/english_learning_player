'use strict';
const {createHash,randomUUID}=require('node:crypto');
const {domainPaths,MAX_ATTEMPTS}=require('./sync-v3-domain.cjs');
const {uniqueTargets}=require('./sync-v3-catalog.cjs');
const hash=v=>createHash('sha256').update(v).digest('hex');
const LIMIT=5,LEASE=120000,BACKOFF=[1000,5000,30000,120000];
function taskFor(domain,task){
  if(domain==='catalog')return {targets:uniqueTargets(task?.targets)};
  const id=task?.id;
  if(typeof id!=='string'||!id||id.length>128||id.includes('/'))throw new TypeError('Invalid recovery source id.');
  if(domain==='progress')return {id};
  if(domain==='wordBank'&&['wordBank','wordContexts'].includes(task.scope))return {id,scope:task.scope};
  throw new TypeError('Invalid recovery task.');
}
function createSourceRecovery({db,FieldValue,operations,now=Date.now,logger=console}){
  const normal=(v,eventId)=>v&&v.kind!=='source_failure'&&v.eventIdHash===hash(eventId)&&Number.isSafeInteger(v.sequence);
  const failure=(v,eventId)=>v?.kind==='source_failure'&&v.eventIdHash===hash(eventId)&&v.eventId===eventId;
  async function run(uid,domain,eventId,input){
    const paths=domainPaths(uid,domain);
    if(typeof eventId!=='string'||!eventId||eventId.length>4096)throw new TypeError('Invalid source event.');
    let task,error;
    try{task=taskFor(domain,input);return await operations[domain]({uid,eventId,task});}
    catch(e){error=e;}
    const ref=db.doc(paths.receipt(eventId));
    return db.runTransaction(async tx=>{
      const old=await tx.get(ref),v=old.data();
      if(old.exists){
        if(normal(v,eventId))return {duplicate:true,sequence:v.sequence};
        if(failure(v,eventId))return {deferred:true,status:v.status};
        throw new Error('Invalid source receipt.');
      }
      const terminal=!task||error instanceof TypeError;
      tx.create(ref,{kind:'source_failure',eventId,eventIdHash:hash(eventId),task:task??null,
        status:terminal?'FAILED':'RETRYABLE',attempts:1,...(!terminal?{dueAtMs:now()+BACKOFF[0]}:{}),
        errorCode:terminal?'invalid_source':'source_retry'});
      return {deferred:true,status:terminal?'FAILED':'RETRYABLE'};
    },{maxAttempts:MAX_ATTEMPTS});
  }
  async function recover(uid,domain,ref){
    const paths=domainPaths(uid,domain),leaseToken=randomUUID();
    const claim=await db.runTransaction(async tx=>{
      const doc=await tx.get(ref),v=doc.data();
      if(!doc.exists||v.kind!=='source_failure'||!['PROCESSING','RETRYABLE'].includes(v.status)||v.dueAtMs>now())return null;
      if(typeof v.eventId!=='string'||ref.path!==paths.receipt(v.eventId)||!failure(v,v.eventId)||
        !Number.isSafeInteger(v.attempts)||v.attempts<0||v.attempts>LIMIT)throw new Error('Invalid source recovery receipt.');
      if(v.attempts===LIMIT){
        tx.update(ref,{status:'FAILED',dueAtMs:FieldValue.delete(),leaseToken:null,errorCode:'attempts_exhausted'});
        return null;
      }
      let task;
      try{task=taskFor(domain,v.task);}catch{
        tx.update(ref,{status:'FAILED',dueAtMs:FieldValue.delete(),leaseToken:null,errorCode:'invalid_task'});return null;
      }
      tx.update(ref,{status:'PROCESSING',leaseToken,attempts:v.attempts+1,dueAtMs:now()+LEASE});
      return {task,eventId:v.eventId,attempts:v.attempts+1};
    },{maxAttempts:MAX_ATTEMPTS});
    if(!claim)return {status:'SKIPPED'};
    let error;
    try{await operations[domain]({uid,eventId:claim.eventId,task:claim.task,sourceRecoveryToken:leaseToken});}catch(e){error=e;}
    return db.runTransaction(async tx=>{
      const doc=await tx.get(ref),v=doc.data();
      if(normal(v,claim.eventId))return {status:'COMPLETED',sequence:v.sequence};
      if(!doc.exists||v.leaseToken!==leaseToken||v.status!=='PROCESSING')return {status:'LEASE_LOST'};
      const terminal=claim.attempts>=LIMIT||error instanceof TypeError,status=terminal?'FAILED':'RETRYABLE';
      tx.update(ref,{status,leaseToken:null,dueAtMs:terminal?FieldValue.delete():now()+BACKOFF[claim.attempts-1],
        errorCode:terminal?'source_failed':'source_retry'});
      return {status};
    },{maxAttempts:MAX_ATTEMPTS});
  }
  async function recoverDue(uid,domain,limit=20){
    if(!Number.isInteger(limit)||limit<1||limit>50)throw new TypeError('Invalid recovery limit.');
    const paths=domainPaths(uid,domain),page=await db.collection(paths.state+'/receipts').where('dueAtMs','<=',now()).orderBy('dueAtMs').limit(limit).get();
    const results=[];
    for(const d of page.docs){
      try{results.push(await recover(uid,domain,d.ref));}
      catch(e){logger.info({domain,operation:'source_recovery',status:'failure'});results.push({status:'ERROR'});}
    }
    return results;
  }
  async function requeueFailed(uid,domain,eventId,expectedAttempts){
    const ref=db.doc(domainPaths(uid,domain).receipt(eventId));
    return db.runTransaction(async tx=>{
      const doc=await tx.get(ref),v=doc.data();
      if(!doc.exists||!failure(v,eventId)||v.status!=='FAILED'||v.attempts!==expectedAttempts)throw new Error('Recovery requeue CAS failed.');
      taskFor(domain,v.task);
      tx.update(ref,{status:'RETRYABLE',attempts:0,dueAtMs:now(),leaseToken:null,errorCode:null});
      return {status:'RETRYABLE'};
    },{maxAttempts:MAX_ATTEMPTS});
  }
  return {run,recoverDue,requeueFailed,recover};
}
module.exports={createSourceRecovery};

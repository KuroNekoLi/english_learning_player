'use strict';
const {collection:scheduledDecisions}=require('../newsroom/scheduled-publication-view.cjs');
const {createHash}=require('node:crypto');
const {firestoreDocumentSizeBytes,SNAPSHOT_SAFE_BYTES}=require('./schemas/account-snapshot.cjs');
const DOMAINS=['catalog','progress','wordBank'];
const PLATFORM_OWNER='platform';
const MAX_ATTEMPTS=3;
const ID=/^[A-Za-z0-9_-]{1,128}$/;
const hash=v=>createHash('sha256').update(v).digest('hex');
const integer=(v,min=0)=>Number.isSafeInteger(v)&&v>=min;
function rootPrefix(uid){
  if(typeof uid!=='string'||!ID.test(uid))throw new TypeError('Invalid owner scope.');
  return uid===PLATFORM_OWNER?'platformCatalog/v1/':'users/'+uid+'/';
}
function domainPaths(uid,domain){
  if(typeof uid!=='string'||!ID.test(uid)||!DOMAINS.includes(domain))throw new TypeError('Invalid domain scope.');
  if(uid===PLATFORM_OWNER&&domain!=='catalog')throw new TypeError('Invalid platform domain scope.');
  const root=rootPrefix(uid);
  const state=root+'syncV3/'+domain+'State';
  return {state,manifest:root+'syncV3/manifest',
    receipt:id=>state+'/receipts/'+hash(id),
    snapshot:g=>state+'/snapshots/g'+g,
    event:(g,s)=>state+'/events/g'+g+'-e'+String(s).padStart(16,'0'),
    projectionKey:(scope,id)=>state+'/projectionKeys/'+hash(scope+'\n'+id)};
}
function initialDomainState(domain,generation=1){
  if(!DOMAINS.includes(domain)||!integer(generation,1))throw new TypeError('Invalid domain generation.');
  return {protocolVersion:3,domain,generation,revision:0,retentionFloor:0,snapshotGeneration:generation,ready:false};
}
function validateDomainState(s,domain){
  if(!s||s.protocolVersion!==3||s.domain!==domain||!DOMAINS.includes(domain)||
    !integer(s.generation,1)||!integer(s.revision)||!integer(s.retentionFloor)||
    s.retentionFloor>s.revision||s.snapshotGeneration!==s.generation||typeof s.ready!=='boolean')
    throw Object.assign(new TypeError('Invalid V3 state.'),{code:'sync_v3_schema_mismatch'});
  return s;
}
async function runDomainProjection({db,FieldValue,uid,domain,eventId,operation,logger=console,publicationId,sourceRecoveryToken,prepare}){
  if(typeof eventId!=='string'||!eventId||eventId.length>4096||typeof prepare!=='function')throw new TypeError('Invalid event.');
  const paths=domainPaths(uid,domain),eventHash=hash(eventId),receiptPath=paths.receipt(eventId),root=rootPrefix(uid);
  const allowedSource=domain==='catalog'?/^(materials|libraryChanges|standaloneSubtitleFiles)\//:domain==='progress'?/^progress\//:/^(wordBank|wordContexts)\//;
  const metrics={domain,operation,event_id_hash:eventHash,attempts:0,document_read_attempts:0,document_write_attempts:0,duplicate_event:false,skipped_noop:false};
  if(publicationId)metrics.publication_id_hash=hash(publicationId);
  const started=Date.now();
  const execute=async()=>{
    return db.runTransaction(async tx=>{
      metrics.attempts++;
      const get=async path=>{metrics.document_read_attempts++;return tx.get(db.doc(path));};
      const receipt=await get(receiptPath);
      let recovering=false;
      if(receipt.exists){
        const data=receipt.data();
        if(data.eventIdHash!==eventHash)throw new Error('Invalid receipt identity.');
        if(data.kind==='source_failure'){
          if(!sourceRecoveryToken||data.status!=='PROCESSING'||data.leaseToken!==sourceRecoveryToken)return {deferred:true,status:data.status};
          recovering=true;
        }else{
          if(!integer(data.generation,1)||!integer(data.sequence))throw new Error('Invalid receipt.');
          metrics.duplicate_event=true;
          return {generation:data.generation,sequence:data.sequence,duplicate:true};
        }
      }else if(sourceRecoveryToken)throw new Error('Recovery receipt missing.');
      const stateSnap=await get(paths.state);
      if(!stateSnap.exists&&uid!==PLATFORM_OWNER){
        throw Object.assign(new Error('V3 user bootstrap required.'),{code:'sync_v3_bootstrap_needed'});
      }
      const state=validateDomainState(stateSnap.data(),domain);
      if(!state.ready)throw Object.assign(new Error('V3 domain not ready.'),{code:'sync_v3_not_ready'});
      const read=path=>{
        if(typeof path!=='string'||!path.startsWith(root)||
          !(allowedSource.test(path.slice(root.length))||
          path.startsWith(paths.state+'/snapshots/')||path.startsWith(paths.state+'/projectionKeys/')))
          throw new Error('Cross-domain or unauthorized projection read.');
        return get(path);
      };
      const decisionReads=new Map();
      const readDecision=path=>{
        const prefix=scheduledDecisions+'/';
        if(domain!=='catalog'||typeof path!=='string'||!path.startsWith(prefix)||
          !/^[a-f0-9]{64}$/.test(path.slice(prefix.length)))throw new Error('Unauthorized publication decision read.');
        if(!decisionReads.has(path))decisionReads.set(path,get(path));
        return decisionReads.get(path);
      };
      const plan=await prepare({read,readDecision,state:structuredClone(state),paths});
      const {events=[],snapshots=[],markers=[]}=plan??{};
      if(!Array.isArray(events)||!Array.isArray(snapshots)||!Array.isArray(markers)||
        events.length+snapshots.length+markers.length>200)throw new TypeError('Invalid projection plan.');
      if(!events.length&&snapshots.length)throw new Error('Snapshot write without event.');
      const scopes=domain==='catalog'?['materials','folders','standaloneSubtitles']:domain==='progress'?['progress']:['wordBank','wordContexts'];
      const writeSet=new Set();
      const validateWrites=(items,sub)=>{
        for(const item of items){
          if(!item||typeof item.path!=='string'||!item.path.startsWith(paths.state+'/'+sub+'/')||
            item.path.slice((paths.state+'/'+sub+'/').length).includes('/')||writeSet.has(item.path)||
            !item.data||typeof item.data!=='object'||firestoreDocumentSizeBytes(item.path.split('/'),item.data)>SNAPSHOT_SAFE_BYTES)
            throw new Error('Invalid projection document.');
          writeSet.add(item.path);
        }
      };
      validateWrites(snapshots,'snapshots');validateWrites(markers,'projectionKeys');
      const revision=state.revision+events.length;
      if(!integer(revision))throw new Error('Revision overflow.');
      for(const e of events){
        if(!e||!scopes.includes(e.entityScope)||typeof e.entityId!=='string'||!e.entityId||e.entityId.includes('/')||
          !['upsert','delete'].includes(e.operation)||!e.payload||typeof e.payload!=='object'||
          firestoreDocumentSizeBytes(paths.event(state.generation,revision).split('/'),e)>SNAPSHOT_SAFE_BYTES)throw new Error('Invalid event plan.');
      }
      const set=(path,data)=>{metrics.document_write_attempts++;tx.set(db.doc(path),data);};
      const create=(path,data)=>{metrics.document_write_attempts++;tx.create(db.doc(path),data);};
      for(const item of [...snapshots,...markers])set(item.path,item.data);
      for(const [i,event] of events.entries()){
        const sequence=state.revision+i+1;
        create(paths.event(state.generation,sequence),{...event,protocolVersion:3,domain,generation:state.generation,sequence,createdAt:FieldValue.serverTimestamp()});
      }
      if(events.length){
        metrics.document_write_attempts++;
        tx.update(db.doc(paths.state),{revision,updatedAt:FieldValue.serverTimestamp()});
      }else metrics.skipped_noop=true;
      (recovering?set:create)(receiptPath,{eventIdHash:eventHash,generation:state.generation,sequence:revision,ignored:!events.length,createdAt:FieldValue.serverTimestamp()});
      return {generation:state.generation,sequence:revision,duplicate:false};
    },{maxAttempts:MAX_ATTEMPTS});
  };
  try{
    let result;
    try{
      result=await execute();
    }catch(e){
      if(e?.code==='sync_v3_bootstrap_needed'&&uid!==PLATFORM_OWNER){
        const {ensureUserSyncV3Bootstrap}=require('./user-bootstrap.cjs');
        await ensureUserSyncV3Bootstrap({db,FieldValue,uid});
        result=await execute();
      }else{
        throw e;
      }
    }
    logger.info({...metrics,result:'success',latency_ms:Date.now()-started});
    return result;
  }catch(e){logger.info({...metrics,result:'failure',terminal_contention:e.code===10||e.code==='ABORTED',latency_ms:Date.now()-started});throw e;}
}
module.exports={DOMAINS,PLATFORM_OWNER,MAX_ATTEMPTS,rootPrefix,domainPaths,initialDomainState,validateDomainState,runDomainProjection};

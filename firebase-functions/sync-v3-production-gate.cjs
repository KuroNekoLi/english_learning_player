'use strict';
// Production-only metadata verification. Uses the provider's existing ADC and
// the owner-installed, read-only Coordinator status helper; never prints tokens.
const {readFileSync}=require('node:fs');
const {join}=require('node:path');
const {spawnSync}=require('node:child_process');
const {hash}=require('./sync-v3-migration-preparation.cjs');
const {freezeRules}=require('./sync-v3-freeze-rules.cjs');
const PROJECT='english-learning-player-auth',REGION='us-central1',BUCKET=PROJECT+'.firebasestorage.app';
const CALLABLES=['syncProgress','manageExplorerLibrary','manageExplorerFile','manageExplorerStorage','scheduledCatalogRetention'];
const PROJECTORS=['projectCatalogMaterialChange','projectCatalogLibraryChange','projectCatalogSubtitleChange','projectCatalogStandaloneSubtitleChange','projectCatalogLearningChange','projectProgressSparseSnapshot','journalWordBankChange','journalWordContextChange','projectV3PublicationInbox','recoverV3PublicationInbox'];
const LEGACY=['journalMaterialChange','journalSubtitleChange','journalLearningChange','journalStandaloneSubtitleChange','journalLibraryChange','journalProgressChange'];
const normalize=s=>String(s??'').replace(/\r\n/g,'\n').trim();
function checkProductionStatus({functions,jobs,rules,coordinator,evidence,now=Date.now(),categoryCutover=false}){
  const callables=categoryCutover?[...CALLABLES,"syncCategoryChange"]:CALLABLES;
  const blockers=[],need=(ok,message)=>{if(!ok)blockers.push(message);};
  const f=new Map(functions.map(x=>[x.name.split('/').at(-1),x])),bindings=[];
  for(const name of [...callables,...PROJECTORS,...LEGACY]){
    const x=f.get(name),env=x?.serviceConfig?.environmentVariables??{};
    need(x?.state==='ACTIVE'&&x?.serviceConfig?.allTrafficOnLatestRevision===true,'FUNCTION_NOT_READY:'+name);
    if(LEGACY.includes(name))need(env.ELP_LEGACY_CATALOG_JOURNAL_ENABLED==='false'||env.ELP_SYNC_PROTOCOL_VERSION==='3','LEGACY_WRITER_ACTIVE:'+name);
    else need(env.ELP_SYNC_PROTOCOL_VERSION==='3','FUNCTION_NOT_V3:'+name);
    if(callables.includes(name))need(env.ELP_SYNC_WRITES_FROZEN==='true','CALLABLE_NOT_FROZEN:'+name);
    const changed=Date.parse(x?.updateTime??''),timeout=Number(x?.serviceConfig?.timeoutSeconds??0);
    need(Number.isFinite(changed)&&timeout>0&&now-changed>=(timeout+10)*1000,'FUNCTION_DRAIN_WINDOW:'+name);
    bindings.push({name,revision:x?.serviceConfig?.revision??null,updateTime:x?.updateTime??null});
  }
  for(const name of ['scheduledCatalogRetention','recoverV3PublicationInbox']){
    const j=jobs.find(x=>x.name.endsWith('/firebase-schedule-'+name+'-'+REGION));
    need(j?.state==='PAUSED','SCHEDULER_NOT_PAUSED:'+name);
  }
  for(const r of rules)need(r.matches===true,'RULES_NOT_FROZEN:'+r.type);
  need(rules.length===2,'RULES_INCOMPLETE');
  const m=coordinator?.maintenance_control,s=m?.global?.active_session,l=m?.central_leases;
  const drained=x=>x?.drained===true&&x.live_count===0&&x.unresolved_publisher===0&&x.expired_jobs===0;
  need(coordinator?.health==='ok'&&coordinator?.readiness==='ready','COORDINATOR_UNHEALTHY');
  need(m?.authority==='vps-coordinator'&&m?.global?.admission==='BLOCKED'&&s?.state==='DRAINED'&&s?.scope_type==='GLOBAL','COORDINATOR_NOT_FROZEN');
  need(drained(l)&&Array.isArray(m?.workers)&&m.workers.length>0&&m.workers.every(w=>w.effective_admission==='BLOCKED'&&drained(w.leases)),'COORDINATOR_NOT_DRAINED');
  need(Number.isFinite(m?.evaluated_at_ms)&&Math.abs(now-m.evaluated_at_ms)<60000&&s?.deadline_at_ms>now+120000,'COORDINATOR_EVIDENCE_STALE');
  if(evidence){
    if(categoryCutover)need(evidence.categoryWriterAttestation==="ALL_CATEGORY_WRITERS_COMPATIBLE_AND_VERIFIED","CATEGORY_WRITER_RELEASE_NOT_ATTESTED");
    need(s?.generation===evidence.freezeGeneration,'FREEZE_GENERATION_MISMATCH');
    need(evidence.ownerAttestation==='ALL_OTHER_PRIVILEGED_WRITERS_STOPPED'&&evidence.restoreVerified===true,'OWNER_DRAIN_OR_RESTORE_NOT_ATTESTED');
    const op=evidence.backupReadback;
    need(op?.done===true&&op?.metadata?.operationState==='SUCCESSFUL'&&!op.error,'FINAL_BACKUP_NOT_SUCCESSFUL');
    const prefix=op?.metadata?.outputUriPrefix;
    need(typeof prefix==='string'&&prefix.startsWith('gs://'+BUCKET+'/_wp37_backups/')&&evidence.backupMetadataPresent===true,'FINAL_BACKUP_NOT_VERIFIED');
    const start=Date.parse(op?.metadata?.startTime??''),end=Date.parse(op?.metadata?.endTime??'');
    need(Number.isFinite(start)&&Number.isFinite(end)&&Number.isSafeInteger(evidence.drainedObservedAtMs)&&evidence.drainedObservedAtMs>=s?.created_at_ms&&start>=evidence.drainedObservedAtMs&&end>=start&&end<=now,'BACKUP_NOT_AFTER_DRAIN');
    // Backup must follow the rule release and the previous revision timeout.
    for(const r of rules)need(start>=Date.parse(r.updateTime??''),'BACKUP_BEFORE_RULE_FREEZE:'+r.type);
    for(const name of [...callables,...PROJECTORS]){
      const x=f.get(name);need(start>=Date.parse(x?.updateTime??'')+(Number(x?.serviceConfig?.timeoutSeconds??0)+10)*1000,'BACKUP_BEFORE_FUNCTION_DRAIN:'+name);
    }
    for(const name of ['scheduledCatalogRetention','recoverV3PublicationInbox']){
      const j=jobs.find(x=>x.name.endsWith('/firebase-schedule-'+name+'-'+REGION));
      // Cloud Scheduler has no reliable pause timestamp in this resource.
      // Operator attestation covers scheduler drain and other Admin SDK users.
      need(!j?.lastAttemptTime||Date.parse(j.lastAttemptTime)<=start,'SCHEDULER_RAN_AFTER_BACKUP:'+name);
    }
  }else blockers.push('FINAL_BACKUP_AND_OWNER_ATTESTATION_REQUIRED');
  return {ok:blockers.length===0,blockers,binding:hash({bindings,rules:rules.map(r=>({type:r.type,ruleset:r.ruleset})),
    jobs:jobs.map(j=>({name:j.name,state:j.state})).sort((a,b)=>a.name.localeCompare(b.name)),
    categoryCutover,categoryWriterAttestation:categoryCutover?evidence?.categoryWriterAttestation??null:null,freezeGeneration:s?.generation??null,backupOperation:evidence?.backupReadback?.name??null,drainedObservedAtMs:evidence?.drainedObservedAtMs??null,ownerAttestation:evidence?.ownerAttestation??null,restoreVerified:evidence?.restoreVerified??null})};
}
async function verifyProductionGate({repoRoot,coordinatorHost,identityFile,evidence,categoryCutover=false}){
  if(process.env.FIRESTORE_EMULATOR_HOST||process.env.FIREBASE_STORAGE_EMULATOR_HOST)throw new Error('Production gate cannot use emulators.');
  if(!/^[a-z_][a-z0-9_.-]*@[A-Za-z0-9][A-Za-z0-9.-]*$/.test(coordinatorHost??'')||!identityFile)throw new Error('Explicit authorized Coordinator SSH target required.');
  const {GoogleAuth}=require('google-auth-library');
  const client=await new GoogleAuth({scopes:['https://www.googleapis.com/auth/cloud-platform']}).getClient();
  const get=async url=>(await client.request({url,method:'GET',timeout:15000})).data;
  const all=async (url,key)=>{
    let token='',result=[];
    for(let i=0;i<10;i++){
      const page=await get(url+(token?'?pageToken='+encodeURIComponent(token):''));
      result.push(...(page[key]??[]));token=page.nextPageToken??'';
      if(!token)return result;
    }
    throw new Error('Metadata pagination bound.');
  };
  const frozen=freezeRules({firestore:readFileSync(join(repoRoot,'firestore.rules'),'utf8'),storage:readFileSync(join(repoRoot,'storage.rules'),'utf8')});
  const [functions,jobs,releases]=await Promise.all([
    all('https://cloudfunctions.googleapis.com/v2/projects/'+PROJECT+'/locations/'+REGION+'/functions','functions'),
    all('https://cloudscheduler.googleapis.com/v1/projects/'+PROJECT+'/locations/'+REGION+'/jobs','jobs'),
    all('https://firebaserules.googleapis.com/v1/projects/'+PROJECT+'/releases','releases')]);
  const rules=[];
  for(const [type,suffix] of [['firestore','cloud.firestore'],['storage','firebase.storage/'+BUCKET]]){
    const r=releases.find(x=>x.name==='projects/'+PROJECT+'/releases/'+suffix);
    if(!r||!r.rulesetName?.startsWith('projects/'+PROJECT+'/rulesets/'))throw new Error('Missing production rules release.');
    const rs=await get('https://firebaserules.googleapis.com/v1/'+r.rulesetName);
    rules.push({type,ruleset:r.rulesetName,updateTime:r.updateTime,matches:rs.source?.files?.length===1&&normalize(rs.source.files[0].content)===normalize(frozen[type])});
  }
  const ssh=spawnSync('ssh',['-i',identityFile,'-p','22','-o','BatchMode=yes','-o','StrictHostKeyChecking=yes','-o','UpdateHostKeys=no','-o','IdentitiesOnly=yes',coordinatorHost,'/usr/local/bin/codepilot-coordinator-status'],{encoding:'utf8',timeout:20000,windowsHide:true,maxBuffer:1024*1024});
  if(ssh.status!==0)throw new Error('Coordinator status unavailable.');
  const coordinator=JSON.parse(ssh.stdout);
  let checked=null;
  if(evidence){
    const op=evidence.backupOperation;
    if(typeof op!=='string'||!op.startsWith('projects/'+PROJECT+'/databases/(default)/operations/')||!/^[-A-Za-z0-9_]+$/.test(op.split('/').at(-1)))throw new Error('Invalid final backup operation.');
    const backupReadback=await get('https://firestore.googleapis.com/v1/'+op);
    const prefix=backupReadback.metadata?.outputUriPrefix??'';
    let present=false;
    if(prefix.startsWith('gs://'+BUCKET+'/_wp37_backups/')){
      const dir=prefix.slice(('gs://'+BUCKET+'/').length).replace(/\/$/,'');
      const object=dir+'/'+dir.split('/').at(-1)+'.overall_export_metadata';
      const metadata=await get('https://storage.googleapis.com/storage/v1/b/'+BUCKET+'/o/'+encodeURIComponent(object));
      present=Number(metadata.size)>0;
    }
    checked={...evidence,backupReadback,backupMetadataPresent:present};
  }
  const status=checkProductionStatus({functions,jobs,rules,coordinator,evidence:checked,categoryCutover});
  const retention=functions.find(x=>x.name.endsWith('/scheduledCatalogRetention'))?.serviceConfig?.environmentVariables??{};
  if(!retention.ELP_SYNC_RETENTION_OWNER_UID||retention.ELP_SYNC_RETENTION_OWNER_UID!==retention.ELP_READONLY_OWNER_UID){
    status.ok=false;status.blockers.push('OWNER_CONFIGURATION_MISMATCH');
  }
  return {...status,uid:retention.ELP_SYNC_RETENTION_OWNER_UID};
}
module.exports={PROJECT,checkProductionStatus,verifyProductionGate};

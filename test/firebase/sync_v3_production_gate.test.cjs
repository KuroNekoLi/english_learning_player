'use strict';
const {test}=require('node:test');
const assert=require('node:assert/strict');
const {checkProductionStatus,PROJECT}=require('../../tool/migrations/sync_v3/sync-v3-production-gate.cjs');
const {activateProductionAtomicMigration}=require('../../tool/migrations/sync_v3/sync-v3-atomic-migration.cjs');
const now=Date.now(),stamp=ms=>new Date(ms).toISOString();
const callables=['syncProgress','manageExplorerLibrary','manageExplorerFile','manageExplorerStorage','scheduledCatalogRetention'];
const projectors=['projectCatalogMaterialChange','projectCatalogLibraryChange','projectCatalogSubtitleChange','projectCatalogStandaloneSubtitleChange','projectCatalogLearningChange','projectProgressSparseSnapshot','journalWordBankChange','journalWordContextChange','projectV3PublicationInbox','recoverV3PublicationInbox'];
const legacy=['journalMaterialChange','journalSubtitleChange','journalLearningChange','journalStandaloneSubtitleChange','journalLibraryChange','journalProgressChange'];
function fixture(){
  const leases={drained:true,live_count:0,unresolved_publisher:0,expired_jobs:0};
  return {now,functions:[...callables,...projectors,...legacy].map(name=>({name:'functions/'+name,state:'ACTIVE',updateTime:stamp(now-900000),
    serviceConfig:{revision:name+'-revision',timeoutSeconds:300,allTrafficOnLatestRevision:true,environmentVariables:{ELP_SYNC_PROTOCOL_VERSION:'3',ELP_SYNC_WRITES_FROZEN:'true',ELP_LEGACY_CATALOG_JOURNAL_ENABLED:'false'}}})),
    jobs:['scheduledCatalogRetention','recoverV3PublicationInbox'].map(n=>({name:'jobs/firebase-schedule-'+n+'-us-central1',state:'PAUSED'})),
    rules:['firestore','storage'].map(type=>({type,matches:true,ruleset:type+'-rules',updateTime:stamp(now-900000)})),
    coordinator:{health:'ok',readiness:'ready',maintenance_control:{authority:'vps-coordinator',evaluated_at_ms:now,
      global:{admission:'BLOCKED',active_session:{state:'DRAINED',scope_type:'GLOBAL',generation:'generation',created_at_ms:now-950000,deadline_at_ms:now+900000}},
      central_leases:{...leases},workers:[{effective_admission:'BLOCKED',leases:{...leases}}]}},
    evidence:{freezeGeneration:'generation',ownerAttestation:'ALL_OTHER_PRIVILEGED_WRITERS_STOPPED',restoreVerified:true,drainedObservedAtMs:now-500000,backupMetadataPresent:true,
      backupReadback:{name:'backup-op',done:true,metadata:{operationState:'SUCCESSFUL',startTime:stamp(now-400000),endTime:stamp(now-300000),outputUriPrefix:'gs://'+PROJECT+'.firebasestorage.app/_wp37_backups/final'}}}};
}
test('production gate requires each independent live constraint and binds authority',()=>{
  const f=fixture(),good=checkProductionStatus(f);
  assert.equal(good.ok,true,JSON.stringify(good.blockers));
  const cases=[
    [x=>x.coordinator.maintenance_control.global.admission='OPEN','COORDINATOR_NOT_FROZEN'],
    [x=>x.coordinator.maintenance_control.central_leases.live_count=1,'COORDINATOR_NOT_DRAINED'],
    [x=>x.functions[0].serviceConfig.environmentVariables.ELP_SYNC_WRITES_FROZEN='false','CALLABLE_NOT_FROZEN'],
    [x=>x.functions[5].serviceConfig.environmentVariables.ELP_SYNC_PROTOCOL_VERSION='2','FUNCTION_NOT_V3'],
    [x=>x.jobs[0].state='ENABLED','SCHEDULER_NOT_PAUSED'],
    [x=>x.rules[0].matches=false,'RULES_NOT_FROZEN'],
    [x=>x.evidence.backupReadback.done=false,'FINAL_BACKUP_NOT_SUCCESSFUL'],
    [x=>x.evidence.backupReadback.metadata.startTime=stamp(now-950000),'BACKUP_NOT_AFTER_DRAIN'],
    [x=>x.evidence.freezeGeneration='wrong','FREEZE_GENERATION_MISMATCH'],
    [x=>x.evidence.restoreVerified=false,'OWNER_DRAIN_OR_RESTORE_NOT_ATTESTED'],
    [x=>x.evidence=null,'FINAL_BACKUP_AND_OWNER_ATTESTATION_REQUIRED']
  ];
  for(const [mutate,expected] of cases){
    const x=fixture();mutate(x);
    const result=checkProductionStatus(x);
    assert.equal(result.ok,false);assert.ok(result.blockers.some(b=>b.startsWith(expected)),JSON.stringify(result.blockers));
  }
  const changed=fixture();changed.functions[0].serviceConfig.revision='new';
  assert.notEqual(checkProductionStatus(changed).binding,good.binding);
});
test('production mutation rejects demo project before provider calls',async()=>{
  await assert.rejects(activateProductionAtomicMigration({db:{projectId:'demo-elp-wp37'}}),/Incorrect production database/);
});

test("category cutover requires the new callable to be frozen, drained and release-attested",()=>{
  const f=fixture();f.categoryCutover=true;
  let r=checkProductionStatus(f);
  assert.equal(r.ok,false);
  assert.ok(r.blockers.includes("FUNCTION_NOT_READY:syncCategoryChange"));
  assert.ok(r.blockers.includes("CATEGORY_WRITER_RELEASE_NOT_ATTESTED"));
  f.functions.push({...structuredClone(f.functions[0]),name:"functions/syncCategoryChange"});
  f.evidence.categoryWriterAttestation="ALL_CATEGORY_WRITERS_COMPATIBLE_AND_VERIFIED";
  r=checkProductionStatus(f);assert.equal(r.ok,true,JSON.stringify(r.blockers));
  f.functions.at(-1).serviceConfig.environmentVariables.ELP_SYNC_WRITES_FROZEN="false";
  assert.ok(checkProductionStatus(f).blockers.includes("CALLABLE_NOT_FROZEN:syncCategoryChange"));
});

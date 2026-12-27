'use strict';
const test=require('node:test'),assert=require('node:assert/strict');
const {initializeApp,deleteApp}=require('firebase-admin/app');
const {getFirestore}=require('firebase-admin/firestore');
const {issueCoordinatorFence,revokeCoordinatorFence}=require('../../firebase-functions/src/content/content-coordinator-authority.cjs');
const {assertFence}=require('../../firebase-functions/src/content/content-publication-fence.cjs');
const projectId='demo-elp-content-vnext',host=process.env.FIRESTORE_EMULATOR_HOST;
if(!/^127\.0\.0\.1:\d+$/.test(host||'')||process.env.GCLOUD_PROJECT!==projectId)throw Error('DEMO_EMULATOR_REQUIRED');
const ref={scope:'private',ownerId:'authority-alice',materialId:'authority-fixture',releaseId:'r1'};
const digest='a'.repeat(64),now=Date.now(),clock=()=>now;
const claim={publicationId:'pub-1',publicationGeneration:1,executionAttempt:1,leaseUntilMs:now+120000,ownerId:ref.ownerId,materialId:ref.materialId,state:'PUBLISHING'};
test('target authority ties epochs to coordinator generation and attempt, denies replay and cross-scope',async()=>{
 const app=initializeApp({projectId},'authority-fixture'),db=getFirestore(app);
 try{
  const head=db.doc('users/'+ref.ownerId+'/privateMaterials/'+ref.materialId),ctrl=head.collection('publicationControl').doc('fence');
  const issue=(c,r=ref,h=digest)=>issueCoordinatorFence(db,r,c,h,{clock});
  const verify=f=>db.runTransaction(tx=>assertFence(tx,db,ref,f,clock),{readOnly:true});
  await assert.rejects(()=>issue({...claim,state:'REQUESTED'}),/AUTHORITY_REJECTED/);
  await assert.rejects(()=>issue({...claim,leaseUntilMs:now-1}),/AUTHORITY_REJECTED/);
  await assert.rejects(()=>issue(claim,{...ref,scope:'platform',ownerId:null}),/AUTHORITY_REJECTED/);
  await assert.rejects(()=>issue(claim,{...ref,ownerId:'bob'}),/AUTHORITY_REJECTED/);
  const first=await issue(claim);
  assert.equal(first.epoch,1);
  assert.equal(first.expectedGeneration,0);
  assert.deepEqual(await issue(claim),first);
  await verify(first);
  await assert.rejects(()=>issue(claim,ref,'b'.repeat(64)),/AUTHORITY_REJECTED/);
  await assert.rejects(()=>issue({...claim,publicationId:'another'}),/AUTHORITY_REJECTED/);
  await assert.rejects(()=>issue({...claim,executionAttempt:2}),/AUTHORITY_REJECTED/);
  await revokeCoordinatorFence(db,ref,claim);
  await assert.rejects(()=>verify(first),/FENCE_REJECTED/);
  await assert.rejects(()=>issue(claim),/AUTHORITY_REJECTED/);
  const retryClaim={...claim,executionAttempt:2},retry=await issue(retryClaim);
  assert.equal(retry.epoch,2);assert.equal(retry.generation,first.generation);
  await verify(retry);
  await assert.rejects(()=>revokeCoordinatorFence(db,ref,claim),/AUTHORITY_REJECTED/);
  await assert.rejects(()=>verify(first),/FENCE_REJECTED/);
  await head.set({generation:1,releaseId:'r1',manifestSha256:digest});
  const next={...claim,publicationId:'pub-2',publicationGeneration:2};
  await revokeCoordinatorFence(db,ref,retryClaim);
  const second=await issue(next,{...ref,releaseId:'r2'},'b'.repeat(64));
  assert.equal(second.epoch,3);assert.equal(second.expectedGeneration,1);
  await assert.rejects(()=>issue(retryClaim),/AUTHORITY_REJECTED/);
  await assert.rejects(()=>verify(retry),/FENCE_REJECTED/);
  await assert.rejects(()=>issueCoordinatorFence(db,{...ref,releaseId:'r2'},{...next,leaseUntilMs:now+120000},'b'.repeat(64),{clock:()=>now+120001}),/AUTHORITY_REJECTED/);
  assert.equal((await ctrl.get()).data().epoch,3);
 }finally{await deleteApp(app);}
});

test('actual Coordinator SQLite lease drives target grant and recovery',async()=>{
 const cp=process.env.WP37_CODEPILOT_ROOT;
 assert.ok(cp);
 const {pathToFileURL}=require('node:url'),{join}=require('node:path'),{mkdtempSync,rmSync}=require('node:fs'),{tmpdir}=require('node:os');
 const store=await import(pathToFileURL(join(cp,'dist/coordinator/store.js')).href);
 const dir=mkdtempSync(join(tmpdir(),'elp-authority-sqlite-'));
 const sql=store.openCoordinatorDatabase(join(dir,'coordinator.sqlite3'));
 const app=initializeApp({projectId},'sqlite-authority-fixture'),db=getFirestore(app);
 const time=Date.now(),workflow={workflow_id:'other-workflow',version:'1.0.0',stages:[
 {id:'FIREBASE_SYNCHRONIZATION',completion_receipts:['firebase_readback']},
 {id:'FINAL_VERIFICATION',completion_receipts:['final_verification']}]};
 const target={project:projectId,bucket:projectId+'.appspot.com',uid:'authority-owner',material_id:'sqlite-fixture'};
 const content={scope:'private',ownerId:target.uid,materialId:target.material_id,releaseId:'r1'};
 try{
  store.registerWorkflow(sql,workflow,time);
  store.issueWorker(sql,{worker_id:'fixture',device_id:'fixture-device',runtime_id:'codepilot',session_id:'session-1',instance_id:'instance-1',platform:'darwin',capabilities:['workflow.other-workflow','elp.native.validate']},time);
  store.createJobs(sql,workflow.workflow_id,[{job_key:'authority-fixture',title:'Fixture',stage:'FIREBASE_SYNCHRONIZATION'}],time);
  const job=store.claimNextJob(sql,'fixture',workflow.workflow_id,30000,time);
  assert.ok(job);
  const lease={worker_id:'fixture',fencing_token:job.fencing_token};
  const payload={quality_review_status:'PASSED',quality_gate:{subtitle_reviewed:true,learning_reviewed:true,content_validation:true}};
  const quality=store.submitQualityReceipt(sql,job.job_id,lease,{receipt_type:'firebase_publication_quality',receipt_sha256:store.hashCanonical(payload),dependency_hash:digest,validator_version:'test',payload},time+1);
  const prepared=store.preparePublication(sql,job.job_id,lease,{idempotency_key:'authority-fixture',manifest_hash:digest,target,quality_receipt_id:quality.receipt_id},time+2);
  const row=store.claimPublication(sql,'publisher-a',time+3);
  assert.equal(row.publication_id,prepared.publication_id);
  const claim=store.readContentPublicationClaim(sql,row.publication_id,'publisher-a',target,time+3);
  const first=await issueCoordinatorFence(db,content,claim,digest,{clock:()=>time+3});
  await db.runTransaction(tx=>assertFence(tx,db,content,first,()=>time+4),{readOnly:true});
  // Revoke target before releasing local claim: no distributed atomicity.
  await revokeCoordinatorFence(db,content,claim);
  store.failPublication(sql,row,'publisher-a','TEMPORARY_IO',time+4);
  const retry=store.claimPublication(sql,'publisher-b',time+5005);
  assert.ok(retry);
  const claim2=store.readContentPublicationClaim(sql,retry.publication_id,'publisher-b',target,time+5005);
  const second=await issueCoordinatorFence(db,content,claim2,digest,{clock:()=>time+5005});
  assert.equal(claim2.executionAttempt,claim.executionAttempt+1);
  assert.equal(claim2.publicationGeneration,claim.publicationGeneration);
  assert.equal(second.epoch,first.epoch+1);
  await assert.rejects(()=>db.runTransaction(tx=>assertFence(tx,db,content,first,()=>time+5006),{readOnly:true}),/FENCE_REJECTED/);
  await db.runTransaction(tx=>assertFence(tx,db,content,second,()=>time+5006),{readOnly:true});
  assert.throws(()=>store.readContentPublicationClaim(sql,row.publication_id,'publisher-a',target,time+5006),/OWNERSHIP_LOST/);
  await revokeCoordinatorFence(db,content,claim2);
  store.finishPublication(sql,retry,'publisher-b',{fixture:true},time+5007);
  console.log('REAL_SQLITE_TO_FIRESTORE_AUTHORITY_PASS');
 }finally{sql.close();rmSync(dir,{recursive:true,force:true});await deleteApp(app);}
});

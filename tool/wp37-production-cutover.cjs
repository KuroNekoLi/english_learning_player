'use strict';
// Operator CLI. check is metadata-only; preview/activate require actual freeze
// and a successful final export, plus explicit owner drain/restore attestation.
const {readFileSync}=require('node:fs');
const {resolve}=require('node:path');
const {PROJECT,verifyProductionGate}=require('../firebase-functions/sync-v3-production-gate.cjs');
const {previewAtomicMigration,activateProductionAtomicMigration}=require('../firebase-functions/sync-v3-atomic-migration.cjs');
async function main(){
  const [mode,...rest]=process.argv.slice(2),args={};
  if(!['check','preview','activate'].includes(mode)||rest.length%2)throw new Error('Invalid cutover command.');
  for(let i=0;i<rest.length;i+=2){
    if(!['--host','--identity','--evidence','--migration-id','--plan-hash','--gate-hash'].includes(rest[i])||Object.hasOwn(args,rest[i]))throw new Error('Invalid argument.');
    args[rest[i]]=rest[i+1];
  }
  const evidence=args['--evidence']?JSON.parse(readFileSync(args['--evidence'],'utf8')):null;
  const opts={repoRoot:resolve(__dirname,'..'),coordinatorHost:args['--host'],identityFile:args['--identity'],evidence};
  const gate=await verifyProductionGate(opts);
  if(mode==='check'||!gate.ok){console.log(JSON.stringify({status:gate.ok?'GO':'NO_GO',blockers:gate.blockers,gateHash:gate.binding}));if(!gate.ok&&mode!=='check')process.exitCode=2;return;}
  const {Firestore}=require('@google-cloud/firestore'),db=new Firestore({projectId:PROJECT});
  try{
    const migrationId=args['--migration-id'];
    if(mode==='preview'){
      const p=await previewAtomicMigration({db,uid:gate.uid,migrationId});
      console.log(JSON.stringify({status:'PREVIEW_ONLY',planHash:p.planHash,gateHash:gate.binding,counts:p.proof.counts,partitionBytes:p.proof.partitionBytes,repairCount:p.proof.repairCount,writeCount:p.writeCount}));
    }else{
      const result=await activateProductionAtomicMigration({db,...opts,migrationId,expectedPlanHash:args['--plan-hash'],expectedGateHash:args['--gate-hash']});
      console.log(JSON.stringify(result));
    }
  }finally{await db.terminate();}
}
main().catch(e=>{console.error('CUTOVER_FAILED',e.code??e.name,e.response?.status??'');process.exitCode=1;});

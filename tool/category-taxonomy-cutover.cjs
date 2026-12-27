"use strict";
// Explicit operator command. No deployment, freeze, backup or attestation is
// performed implicitly. check/preview are read-only; activate is gated.
const {readFileSync}=require("node:fs"),{resolve}=require("node:path");
const {PROJECT,verifyProductionGate}=require("./migrations/sync_v3/sync-v3-production-gate.cjs");
const {previewCategoryBootstrap}=require("../firebase-functions/src/explorer/category-taxonomy.cjs");
const {activateProductionCategorySnapshot}=require("./migrations/sync_v3/category-taxonomy-activation.cjs");
async function main(){
  const [mode,...rest]=process.argv.slice(2),args={};
  if(!["check","preview","activate"].includes(mode)||rest.length%2)throw new Error("Invalid category cutover command.");
  for(let i=0;i<rest.length;i+=2){
    if(!["--host","--identity","--evidence","--plan-hash","--gate-hash"].includes(rest[i])||Object.hasOwn(args,rest[i]))throw new Error("Invalid argument.");
    args[rest[i]]=rest[i+1];
  }
  const evidence=args["--evidence"]?JSON.parse(readFileSync(args["--evidence"],"utf8")):null;
  const opts={repoRoot:resolve(__dirname,".."),coordinatorHost:args["--host"],identityFile:args["--identity"],evidence,categoryCutover:true};
  const gate=await verifyProductionGate(opts);
  if(mode==="check"||!gate.ok){
    console.log(JSON.stringify({status:gate.ok?"GO":"NO_GO",blockers:gate.blockers,gateHash:gate.binding}));
    if(!gate.ok)process.exitCode=2;return;
  }
  const adminRequire=require("node:module").createRequire(resolve(__dirname,"../firebase-functions/package.json"));
  const {Firestore}=adminRequire("@google-cloud/firestore"),db=new Firestore({projectId:PROJECT});
  try{
    if(mode==="preview")console.log(JSON.stringify({status:"PREVIEW_ONLY",gateHash:gate.binding,...await previewCategoryBootstrap({db,uid:gate.uid})}));
    else console.log(JSON.stringify(await activateProductionCategorySnapshot({db,...opts,expectedPlanHash:args["--plan-hash"],expectedGateHash:args["--gate-hash"]})));
  }finally{await db.terminate();}
}
main().catch(e=>{console.error("CATEGORY_CUTOVER_FAILED",e.code??e.name,e.response?.status??"");process.exitCode=1;});

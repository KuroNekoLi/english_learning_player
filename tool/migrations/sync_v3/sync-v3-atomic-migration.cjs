'use strict';
// Transactional first-cutover core. Production mutation is gated below.
// The live owner-controlled orchestrator must supply a verified freeze authority,
// including actual coordinator, rules, functions, backup and privileged writers.
const {domainPaths,validateDomainState}=require('../../../firebase-functions/src/sync_v3/domain.cjs');
const {stable,hash,guard}=require('./sync-v3-migration-preparation.cjs');
const {planCanonicalReconciliation}=require('./sync-v3-canonical-reconciliation.cjs');
const {buildV3Backfill}=require('./sync-v3-backfill.cjs');
const {firestoreDocumentSizeBytes,SNAPSHOT_SAFE_BYTES}=require('../../../firebase-functions/src/sync_v3/schemas/account-snapshot.cjs');
const DOMAINS=['catalog','progress','wordBank'];
const MAX_ROWS=10000,MAX_WRITES=250,MAX_BYTES=8*1024*1024;
const version=d=>d.updateTime.seconds+':'+d.updateTime.nanoseconds;
const pathOrder=(a,b)=>a.path<b.path?-1:a.path>b.path?1:0;
async function captureInTransaction({db,tx,uid,materialRefs}){
  const root='users/'+uid+'/',rows=[],counts={},seen=new Set();
  const append=d=>{
    if(!d.exists)return;
    const path=d.ref.path.slice(root.length);
    if(!d.ref.path.startsWith(root)||seen.has(path)||rows.length>=MAX_ROWS||!d.updateTime)
      throw new Error('Atomic migration source bounds or duplicate.');
    seen.add(path);rows.push({path,fields:d.data(),version:version(d)});
    const k=path.split('/')[0];counts[k]=(counts[k]??0)+1;
  };
  const query=async scope=>{
    const page=await tx.get(db.collection(root+scope).orderBy('__name__').limit(MAX_ROWS+1));
    if(page.size>MAX_ROWS)throw new Error('Atomic migration collection bound.');
    return page.docs;
  };
  const parents=await query('materials');
  for(const d of parents)append(d);
  // listDocuments before the transaction also identifies child-only parents.
  // It is not a substitute for a real external writer freeze. Query reads
  // protect existing/new live parents; explicitly read known child-only refs.
  const refs=new Map([...materialRefs,...parents.map(d=>d.ref)].map(ref=>[ref.path,ref]));
  if(refs.size>MAX_ROWS)throw new Error('Atomic migration material bound.');
  const children=[...refs.values()].flatMap(ref=>[
    ref.collection('subtitleTracks').doc('en'),ref.collection('subtitleTracks').doc('zh'),
    ref.collection('learningDocuments').doc('current')]);
  for(let i=0;i<children.length;i+=80){
    for(const d of await tx.getAll(...children.slice(i,i+80)))append(d);
  }
  for(const scope of ['libraryChanges','standaloneSubtitleFiles','progress','wordBank','wordContexts'])
    for(const d of await query(scope))append(d);
  rows.sort(pathOrder);
  const assets=await query('mediaAssets'),identities=await query('materialIdentities');
  const assetMap=new Map(assets.map(d=>[d.id,d.data()])),identityMap=new Map(identities.map(d=>[d.id,d.data()]));
  for(const d of parents){
    const m=d.data(),a=assetMap.get(m.audioAssetId),i=identityMap.get(m.assetSha256);
    if(m.status!=='cloudReady')continue;
    if(!a||a.ownerId!==uid||a.sha256!==m.assetSha256||a.byteLength!==m.byteLength||
      !i||i.ownerId!==uid||i.sha256!==m.assetSha256||i.materialId!==d.id)throw new Error('Atomic migration asset identity mismatch.');
  }
  const indexes=[...assets,...identities].map(d=>({path:d.ref.path.slice(root.length),fields:d.data(),version:version(d)})).sort(pathOrder);
  if(rows.length+indexes.length>MAX_ROWS)throw new Error('Atomic migration total source bound.');
  return {rows,counts,sourceHash:hash(rows),identityHash:hash(indexes),identityCount:indexes.length};
}
async function readPlan({db,tx,uid,migrationId,materialRefs}){
  if(!/^[a-f0-9]{32}$/.test(migrationId??''))throw new TypeError('Invalid migration ID.');
  const root='users/'+uid+'/',paths=Object.fromEntries(DOMAINS.map(d=>[d,domainPaths(uid,d)]));
  const marker=db.doc(root+'syncV3Migrations/'+migrationId);
  const legacy=db.doc(root+'syncV2/state');
  const [v2,manifest,receipt,...states]=await tx.getAll(legacy,db.doc(paths.catalog.manifest),marker,...DOMAINS.map(d=>db.doc(paths[d].state)));
  if(manifest.exists||receipt.exists||states.some(d=>d.exists))throw new Error('V3 activation already exists.');
  const epoch=v2.data()?.epoch;
  if(!Number.isSafeInteger(epoch)||epoch<1||epoch>=Number.MAX_SAFE_INTEGER)throw new Error('Invalid legacy generation.');
  const generations=Object.fromEntries(DOMAINS.map(d=>[d,epoch+1]));
  const capture=await captureInTransaction({db,tx,uid,materialRefs});
  const repair=await planCanonicalReconciliation({uid,generations,migrationId,capture});
  const changes=repair.proof.changes,overrides=new Map(changes.map(c=>[c.path,c.fields]));
  const built=await buildV3Backfill({uid,generations,sourceRows:capture.rows.map(r=>({...r,fields:overrides.get(r.path)??r.fields})),partitionCount:4,wordBaselineId:migrationId});
  const documents=built.documents.map(d=>({path:d.path,data:DOMAINS.some(k=>paths[k].state===d.path)?{...validateDomainState(d.data,d.data.domain),ready:true}:d.data}));
  const proof={protocolVersion:3,uid,migrationId,generations,sourceHash:capture.sourceHash,identityHash:capture.identityHash,
    sourceCounts:capture.counts,identityCount:capture.identityCount,legacyVersion:version(v2),legacyHash:hash(v2.data()),
    counts:built.counts,partitionBytes:built.catalogPartitionBytes,repairCount:changes.length,repairHash:hash(changes),documentsHash:hash(documents)};
  const planHash=hash(proof),manifestData={protocolVersion:3,status:'ACTIVE',migrationId,planHash};
  const receiptData={status:'ACTIVATED_FROZEN',migrationId,planHash,proof};
  const writes=[...changes.map(c=>({path:root+c.path,data:c.fields,create:false})),
    ...documents.map(d=>({...d,create:true})),
    {path:paths.catalog.manifest,data:manifestData,create:true},{path:marker.path,data:receiptData,create:true}];
  if(writes.length>MAX_WRITES||writes.some(w=>firestoreDocumentSizeBytes(w.path.split('/'),w.data)>SNAPSHOT_SAFE_BYTES)||
    Buffer.byteLength(JSON.stringify(stable(writes)))>MAX_BYTES)throw new Error('Atomic migration write bound.');
  // Create-only targets must not already exist (including stale staged docs).
  const existing=await tx.getAll(...documents.map(d=>db.doc(d.path)));
  if(existing.some(d=>d.exists))throw new Error('Atomic migration target already exists.');
  return {proof,planHash,writes};
}
async function previewAtomicMigration({db,uid,migrationId}){
  // The caller chooses an explicitly authorized DB. Read-only even if
  // production; no credential or source document values are returned.
  domainPaths(uid,'catalog');
  const materialRefs=await db.collection('users/'+uid+'/materials').listDocuments();
  if(materialRefs.length>MAX_ROWS)throw new Error('Atomic migration material bound.');
  return db.runTransaction(async tx=>{
    const {proof,planHash,writes}=await readPlan({db,tx,uid,migrationId,materialRefs});
    return {proof,planHash,writeCount:writes.length};
  },{readOnly:true});
}
async function activateAtomicMigrationFixture({db,uid,migrationId,expectedPlanHash}){
  // Fixture-only mutation. Do not expose a production apply until live freeze
  // verification (not a caller assertion) and owner-operated release exist.
  guard(db,uid);
  if(!/^[a-f0-9]{64}$/.test(expectedPlanHash??''))throw new Error('Reviewed plan hash required.');
  const materialRefs=await db.collection('users/'+uid+'/materials').listDocuments();
  if(materialRefs.length>MAX_ROWS)throw new Error('Atomic migration material bound.');
  return db.runTransaction(async tx=>{
    const {proof,planHash,writes}=await readPlan({db,tx,uid,migrationId,materialRefs});
    if(planHash!==expectedPlanHash)throw new Error('Atomic migration plan changed.');
    for(const w of writes){
      if(w.create)tx.create(db.doc(w.path),w.data);
      else tx.set(db.doc(w.path),w.data);
    }
    return {status:'ACTIVATED_FROZEN_FIXTURE',planHash,counts:proof.counts,writeCount:writes.length,repairCount:proof.repairCount};
  },{maxAttempts:3});
}
// Production mutation path is independent of the fixture guard. It accepts only
// the fixed production project, fresh independently fetched provider evidence,
// and the reviewed source+authority digest. No caller-provided boolean bypass.
async function activateProductionAtomicMigration({db,repoRoot,coordinatorHost,identityFile,evidence,migrationId,expectedPlanHash,expectedGateHash}){
  const {PROJECT,verifyProductionGate}=require('./sync-v3-production-gate.cjs');
  if(db.projectId!==PROJECT||process.env.FIRESTORE_EMULATOR_HOST)throw new Error('Incorrect production database.');
  if(!/^[a-f0-9]{64}$/.test(expectedPlanHash??'')||!/^[a-f0-9]{64}$/.test(expectedGateHash??''))throw new Error('Reviewed source and authority digests required.');
  const options={repoRoot,coordinatorHost,identityFile,evidence},gate=await verifyProductionGate(options);
  if(!gate.ok||gate.binding!==expectedGateHash)throw new Error('Production freeze gate rejected.');
  const uid=gate.uid,materialRefs=await db.collection('users/'+uid+'/materials').listDocuments();
  if(materialRefs.length>MAX_ROWS)throw new Error('Atomic migration material bound.');
  return db.runTransaction(async tx=>{
    const {proof,planHash,writes}=await readPlan({db,tx,uid,migrationId,materialRefs});
    if(planHash!==expectedPlanHash)throw new Error('Atomic migration plan changed.');
    const fresh=await verifyProductionGate(options);
    if(!fresh.ok||fresh.binding!==expectedGateHash||fresh.uid!==uid)throw new Error('Production authority changed.');
    for(const w of writes){if(w.create)tx.create(db.doc(w.path),w.data);else tx.set(db.doc(w.path),w.data);}
    return {status:'ACTIVATED_FROZEN',planHash,counts:proof.counts,writeCount:writes.length,repairCount:proof.repairCount};
  },{maxAttempts:1});
}
module.exports={previewAtomicMigration,activateAtomicMigrationFixture,activateProductionAtomicMigration};

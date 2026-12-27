'use strict';
// Phase 3.2: deliberately restricted to local demo emulator.
// No production write or activation entrypoint.
const {createHash}=require('node:crypto');
const {isDeepStrictEqual}=require('node:util');
const {domainPaths}=require('../../../firebase-functions/src/sync_v3/domain.cjs');
const {buildV3Backfill}=require('./sync-v3-backfill.cjs');
const {sourceTarget}=require('../../../firebase-functions/src/sync_v3/catalog.cjs');
const DOMAINS=['catalog','progress','wordBank'];
const PAGE=100,MAX_SOURCE=30000,MAX_STAGE=10000;
const stable=v=>{
  if(v===null||typeof v!=='object')return v;
  if(typeof v.toMillis==='function'&&Number.isSafeInteger(v.seconds)&&Number.isInteger(v.nanoseconds))return {$timestamp:[v.seconds,v.nanoseconds]};
  if(Array.isArray(v))return v.map(stable);
  return Object.fromEntries(Object.keys(v).sort().map(k=>[k,stable(v[k])]));
};
const hash=v=>createHash('sha256').update(JSON.stringify(stable(v))).digest('hex');
function guard(db,uid){
  domainPaths(uid,'catalog');
  if(db.projectId!=='demo-elp-wp37'||!/^(localhost|127\.0\.0\.1):[0-9]+$/.test(process.env.FIRESTORE_EMULATOR_HOST??''))throw new Error('Migration preparation is emulator-only.');
}
async function captureSource({db,uid}){
  guard(db,uid);
  const root='users/'+uid+'/',rows=[],counts={},seen=new Set();
  const append=(path,doc)=>{
    if(!doc.exists)return;
    if(seen.has(path)||rows.length>=MAX_SOURCE)throw new Error('Source capture bounds or duplicate.');
    if(!doc.updateTime)throw new Error('Source update time missing.');
    seen.add(path);rows.push({path,fields:doc.data(),version:doc.updateTime.seconds+':'+doc.updateTime.nanoseconds});
    const group=path.split('/')[0];counts[group]=(counts[group]??0)+1;
  };
  // Explicit finite owner-scoped enumeration. listDocuments includes missing
  // material parents with subcollections; don't silently omit child-only data.
  const materialRefs=await db.collection(root+'materials').listDocuments();
  if(materialRefs.length>MAX_SOURCE)throw new Error('Material enumeration bound exceeded.');
  for(let i=0;i<materialRefs.length;i+=20){
    const refs=materialRefs.slice(i,i+20).flatMap(ref=>[ref,ref.collection('subtitleTracks').doc('en'),ref.collection('subtitleTracks').doc('zh'),ref.collection('learningDocuments').doc('current')]);
    for(const doc of await db.getAll(...refs))append(doc.ref.path.slice(root.length),doc);
  }
  for(const scope of ['libraryChanges','standaloneSubtitleFiles','progress','wordBank','wordContexts']){
    let after=null;
    for(;;){
      let q=db.collection(root+scope).orderBy('__name__').limit(PAGE);
      if(after)q=q.startAfter(after);
      const page=await q.get();
      for(const doc of page.docs){
        const path=scope+'/'+doc.id;
        // Fail on unknown library fields rather than silently dropping data.
        if(scope==='libraryChanges')sourceTarget(path);
        append(path,doc);
      }
      if(page.size<PAGE)break;
      after=page.docs.at(-1);
    }
  }
  rows.sort((a,b)=>a.path<b.path?-1:a.path>b.path?1:0);
  return {rows,counts,sourceHash:hash(rows.map(({path,fields,version})=>({path,fields,version})))};
}
async function makeMigrationPlan({db,uid,generations,partitionCount=4,migrationId}){
  guard(db,uid);
  if(typeof migrationId!=='string'||!/^[a-f0-9]{32}$/.test(migrationId))throw new TypeError('Invalid migration ID.');
  const root=domainPaths(uid,'catalog').manifest;
  const stateRefs=DOMAINS.map(d=>db.doc(domainPaths(uid,d).state));
  const current=await db.getAll(db.doc(root),...stateRefs);
  if(current.some(d=>d.exists))throw new Error('V3 state already exists; this first-cutover plan cannot overwrite it.');
  const capture=await captureSource({db,uid});
  const built=await buildV3Backfill({uid,generations,sourceRows:capture.rows,partitionCount,wordBaselineId:migrationId});
  const documents=built.documents.filter(d=>!stateRefs.some(ref=>ref.path===d.path));
  if(documents.length>MAX_STAGE)throw new Error('Stage bound exceeded.');
  const metadata={protocolVersion:3,migrationId,uid,sourceHash:capture.sourceHash,sourceCounts:capture.counts,
    generations,partitionCount,counts:built.counts,catalogPartitionBytes:built.catalogPartitionBytes,
    states:built.states,documentsHash:hash(documents)};
  return {metadata,planHash:hash(metadata),documents};
}
function markerPath(uid,id){return 'users/'+uid+'/syncV3Migrations/'+id;}
async function stageMigration({db,uid,plan,expectedPlanHash}){
  guard(db,uid);
  const m=plan.metadata;
  if(m.uid!==uid||plan.planHash!==expectedPlanHash||hash(m)!==expectedPlanHash||
    hash(plan.documents)!==m.documentsHash||plan.documents.length>MAX_STAGE)throw new Error('Migration plan integrity mismatch.');
  // Rebuild from source to prevent caller-supplied writes or changed capture.
  const fresh=await makeMigrationPlan({db,uid,generations:m.generations,partitionCount:m.partitionCount,migrationId:m.migrationId});
  if(fresh.planHash!==expectedPlanHash)throw new Error('Source changed; plan no longer valid.');
  const marker=db.doc(markerPath(uid,m.migrationId));
  await db.runTransaction(async tx=>{
    const d=await tx.get(marker);
    if(d.exists){if(d.data().planHash!==expectedPlanHash)throw new Error('Migration ID collision.');return;}
    tx.create(marker,{status:'STAGING',planHash:expectedPlanHash,sourceHash:m.sourceHash,protocolVersion:3});
  },{maxAttempts:3});
  let created=0,reused=0;
  for(let i=0;i<fresh.documents.length;i+=20){
    const batch=fresh.documents.slice(i,i+20);
    const result=await db.runTransaction(async tx=>{
      const old=await Promise.all(batch.map(d=>tx.get(db.doc(d.path))));
      let n=0;
      for(const [j,d] of batch.entries()){
        if(old[j].exists){if(!isDeepStrictEqual(stable(old[j].data()),stable(d.data)))throw new Error('Staged document mismatch.');}
        else{tx.create(db.doc(d.path),d.data);n++;}
      }
      return n;
    },{maxAttempts:3});
    created+=result;reused+=batch.length-result;
  }
  const readback=[];
  for(let i=0;i<fresh.documents.length;i+=20){
    const batch=fresh.documents.slice(i,i+20),docs=await db.getAll(...batch.map(d=>db.doc(d.path)));
    for(const [j,d] of docs.entries()){
      if(!d.exists||!isDeepStrictEqual(stable(d.data()),stable(batch[j].data)))throw new Error('Staged readback mismatch.');
      readback.push({path:batch[j].path,data:d.data()});
    }
  }
  if(hash(readback)!==m.documentsHash)throw new Error('Staged digest mismatch.');
  const end=await captureSource({db,uid});
  if(end.sourceHash!==m.sourceHash)throw new Error('Source changed during staging.');
  // No public state pointer or manifest is written in Phase 3.2.
  await db.runTransaction(async tx=>{
    const d=await tx.get(marker);
    if(d.data()?.planHash!==expectedPlanHash)throw new Error('Staging marker changed.');
    tx.update(marker,{status:'STAGED_VERIFIED',documentsHash:m.documentsHash,documentCount:readback.length});
  },{maxAttempts:3});
  return {status:'STAGED_VERIFIED',planHash:expectedPlanHash,created,reused,documentCount:readback.length,counts:m.counts};
}
module.exports={captureSource,makeMigrationPlan,stageMigration,guard,stable,hash,markerPath};

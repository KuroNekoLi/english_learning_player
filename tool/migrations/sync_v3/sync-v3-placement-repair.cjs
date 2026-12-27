'use strict';
// Read-only placement repair preview against an imported local emulator.
// No mutation entrypoint. Preserve displayed placement and fail closed on ambiguity.
const {isDeepStrictEqual}=require('node:util');
const {guard,captureSource,stable,hash}=require('./sync-v3-migration-preparation.cjs');
const {sourceTarget,authoritativeRecord}=require('../../../firebase-functions/src/sync_v3/catalog.cjs');
const same=(a,b)=>isDeepStrictEqual(stable(a),stable(b));
const sortIds=v=>[...v].sort();
async function previewPlacementRepair({db,uid}){
  guard(db,uid);
  const root='users/'+uid+'/',capture=await captureSource({db,uid});
  const [state,legacy]=await db.getAll(db.doc(root+'syncV2/state'),db.doc(root+'snapshots/catalog'));
  const v=legacy.data(),s=state.data();
  if(!s||!v||v.epoch!==s.epoch||v.highWater!==s.catalogRevision)throw new Error('V2 cursor mismatch.');
  const source=new Map(capture.rows.map(row=>[row.path,row]));
  const targets=new Map();
  for(const row of capture.rows){
    if(!['materials','libraryChanges','standaloneSubtitleFiles'].includes(row.path.split('/')[0]))continue;
    const target=sourceTarget(row.path);targets.set(target.scope+':'+target.id,target);
  }
  const read=async path=>{const r=source.get(path.slice(root.length));return {exists:!!r,data:()=>r?.fields};};
  const live={folders:[],materials:[]};
  for(const t of targets.values()){
    if(!['folders','materials'].includes(t.scope))continue;
    const record=await authoritativeRecord({read,uid,target:t,generation:s.epoch+1,sequence:0});
    if(record)live[t.scope].push(record);
  }
  const folders=new Set(live.folders.map(f=>f.id)),old=new Map(v.materials.map(m=>[m.id,m])),repairs=[],rejected=[],diagnostics={};
  const count=k=>{diagnostics[k]=(diagnostics[k]??0)+1;};
  const rootFolders=new Set(live.folders.filter(f=>!f.parentId).map(f=>f.id));
  for(const m of live.materials){
    const dangling=m.folderIds.filter(id=>!folders.has(id));
    if(!dangling.length)continue;
    const valid=m.folderIds.filter(id=>folders.has(id)),prior=old.get(m.id);
    const path='libraryChanges/materialFolders_'+m.id,row=source.get(path);
    if(!row||!prior||!Array.isArray(prior.folderIds)){count('missingPlacementEvidence');rejected.push(m.id);continue;}
    const pv=prior.libraryFields?.materialFolders,cv=row.fields;
    const reasons=[];
    if(!Number.isSafeInteger(cv.revision)||cv.revision<1||cv.revision>=Number.MAX_SAFE_INTEGER)reasons.push('invalidCanonicalRevision');
    if(!dangling.every(id=>source.has('libraryChanges/folderDeleted_'+id)))reasons.push('missingDeletionProof');
    if(!prior.folderIds.every(id=>folders.has(id)))reasons.push('v2ReferencesCanonicalDeletedFolder');
    if(reasons.length){for(const reason of reasons)count(reason);rejected.push(m.id);continue;}
    if(!prior.folderIds.length)count('v2Unplaced');
    else if(prior.folderIds.every(id=>rootFolders.has(id)))count('v2RootOnly');
    else count('v2ExistingCategory');
    const versionKnown=pv&&Number.isSafeInteger(pv.revision)&&typeof pv.opId==='string'&&typeof cv.opId==='string';
    const cmp=versionKnown?(pv.revision-cv.revision||pv.opId.localeCompare(cv.opId)):null;
    count(cmp===null?'unknownV2Version':cmp>0?'v2VersionNewer':cmp<0?'canonicalVersionNewer':'sameVersion');
    const removalMatches=same(sortIds(valid),sortIds(prior.folderIds));
    // A strictly newer V2 field version may be used only when it does not
    // discard any valid canonical placement and the deleted refs are proven.
    const newerV2=cmp>0&&valid.every(id=>prior.folderIds.includes(id))&&pv.revision<Number.MAX_SAFE_INTEGER;
    if(!removalMatches&&!newerV2){count('unresolvedPlacementDifference');rejected.push(m.id);continue;}
    const value=removalMatches?valid:prior.folderIds;
    repairs.push({path,version:row.version,previous:row.fields,value:JSON.stringify(sortIds(value)),
      revision:Math.max(cv.revision,versionKnown?pv.revision:0)+1,deletedIds:dangling});

  }
  const folderConflictDiagnostics={};
  const record=k=>{folderConflictDiagnostics[k]=(folderConflictDiagnostics[k]??0)+1;};
  const compareTime=(a,b)=>{
    const [as,an]=a.split(':').map(Number),[bs,bn]=b.split(':').map(Number);
    return as-bs||an-bn;
  };
  for(const prior of v.folders){
    if(folders.has(prior.id))continue;
    record('v2OnlyFolder');
    const name=source.get('libraryChanges/folderName_'+prior.id),deleted=source.get('libraryChanges/folderDeleted_'+prior.id),parent=source.get('libraryChanges/folderParent_'+prior.id);
    if(!deleted){record('noDeletionMarker');continue;}
    record(deleted.fields.value==='1'?'deletionValueOne':deleted.fields.value==='0'?'deletionValueZero':'otherDeletionValue');
    if(!name){record('noCanonicalName');continue;}
    const order=compareTime(name.version,deleted.version);
    record(order>0?'nameWrittenAfterDelete':order<0?'deleteWrittenAfterName':'sameWriteTime');
    if(name.fields.value===prior.name)record('displayNameMatchesSource');
    if((parent?.fields.value||null)===prior.parentId)record('displayParentMatchesSource');
    const fv=prior.libraryFields?.folderName;
    if(fv?.revision===name.fields.revision&&fv?.opId===name.fields.opId)record('displayNameVersionMatchesSource');
  }
  const legacyFolderIds=new Set(v.folders.map(f=>f.id));
  for(const f of live.folders)if(!legacyFolderIds.has(f.id))record('canonicalOnlyFolder');
  const proof={uid,sourceHash:capture.sourceHash,stateVersion:state.updateTime.seconds+':'+state.updateTime.nanoseconds,
    snapshotVersion:legacy.updateTime.seconds+':'+legacy.updateTime.nanoseconds,repairs,rejected,diagnostics,folderConflictDiagnostics};
  return {proof,planHash:hash(proof)};
}
module.exports={previewPlacementRepair};

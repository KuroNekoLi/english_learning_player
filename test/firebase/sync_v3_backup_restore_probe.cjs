'use strict';
// Run only against an isolated, imported local Firestore emulator.
// Report aggregate counts, not document values, account IDs or private content.
const assert=require('node:assert/strict');
const {makeMigrationPlan,stageMigration,captureSource,stable}=require('../../tool/migrations/sync_v3/sync-v3-migration-preparation.cjs');
const {combineCatalogPartitions}=require('../../firebase-functions/src/sync_v3/catalog-partitions.cjs');
const {isDeepStrictEqual}=require('node:util');
const equal=(a,b)=>isDeepStrictEqual(stable(a),stable(b));
const {sourceTarget,authoritativeRecord}=require('../../firebase-functions/src/sync_v3/catalog.cjs');
const {previewPlacementRepair}=require('../../tool/migrations/sync_v3/sync-v3-placement-repair.cjs');
const {previewCanonicalReconciliation,applyCanonicalReconciliation}=require('../../tool/migrations/sync_v3/sync-v3-canonical-reconciliation.cjs');
const {previewAtomicMigration,activateAtomicMigrationFixture}=require('../../tool/migrations/sync_v3/sync-v3-atomic-migration.cjs');
const {domainPaths}=require('../../firebase-functions/src/sync_v3/domain.cjs');
const {captureRehearsalBackup,beginRehearsal,activateRehearsal,finishRehearsal}=require('../../tool/migrations/sync_v3/sync-v3-cutover-rehearsal.cjs');
async function auditPlacement(db,uid,generation,v2){
  const captured=await captureSource({db,uid}),source=new Map(captured.rows.map(r=>[r.path,r.fields]));
  const targets=new Map();
  for(const r of captured.rows){
    if(!['materials','libraryChanges','standaloneSubtitleFiles'].includes(r.path.split('/')[0]))continue;
    const t=sourceTarget(r.path);targets.set(t.scope+':'+t.id,t);
  }
  const read=async path=>{const v=source.get(path.slice(('users/'+uid+'/').length));return {exists:v!==undefined,data:()=>v};};
  const live={materials:[],folders:[],standaloneSubtitles:[]};
  for(const target of targets.values()){
    const v=await authoritativeRecord({read,uid,target,generation,sequence:0});
    if(v)live[target.scope].push(v);
  }
  const folders=new Set(live.folders.map(r=>r.id)),roots=live.folders.filter(r=>!r.parentId);
  const missingIds=new Set(),affected=[];
  let deletedRef=0,absentName=0,other=0,unplacedAfterRemoval=0,refCount=0,v2Affected=0;
  for(const m of live.materials){
    const missing=m.folderIds.filter(id=>!folders.has(id));
    if(!missing.length)continue;
    affected.push(m.id);
    if(m.folderIds.length===missing.length)unplacedAfterRemoval++;
    refCount+=missing.length;
    for(const id of missing){
      missingIds.add(id);
      if(source.has('libraryChanges/folderDeleted_'+id))deletedRef++;
      else if(!source.has('libraryChanges/folderName_'+id))absentName++;
      else other++;
    }
  }
  const oldFolders=new Set(v2.folders.map(f=>f.id));
  for(const m of v2.materials)if(m.folderIds.some(id=>!oldFolders.has(id)))v2Affected++;
  return {status:affected.length?'PLACEMENT_BLOCKED':'PLACEMENT_VALID',affectedMaterials:affected.length,missingFolderIds:missingIds.size,
    danglingReferences:refCount,deletedFolderReferences:deletedRef,missingFolderNameReferences:absentName,otherReferences:other,
    wouldBecomeUnplaced:unplacedAfterRemoval,v2AffectedMaterials:v2Affected,v2StillContainsDeletedFolders:[...missingIds].filter(id=>oldFolders.has(id)).length,
    canonicalLiveFolders:folders.size,rootCount:roots.length,sourceCounts:captured.counts};
}
async function main(){
  assert.match(process.env.FIRESTORE_EMULATOR_HOST??'',/^(localhost|127\.0\.0\.1):\d+$/);
  assert.equal(process.env.ELP_RUN_BACKUP_RESTORE_PROBE,'1');
  const {Firestore}=require('@google-cloud/firestore');
  const db=new Firestore({projectId:'demo-elp-wp37'});
  try{
    const users=await db.collection('users').listDocuments();
    const counts={};
    for(const group of ['materials','subtitleTracks','learningDocuments','mediaAssets','materialIdentities','libraryChanges','standaloneSubtitleFiles','progress','wordBank','wordContexts']){
      counts[group]=(await db.collectionGroup(group).count().get()).data().count;
    }
    const historicalSidecars={subtitleTracks:0,learningDocuments:0};
    for(const d of (await db.collectionGroup('subtitleTracks').get()).docs)if(!['en','zh'].includes(d.id))historicalSidecars.subtitleTracks++;
    for(const d of (await db.collectionGroup('learningDocuments').get()).docs)if(d.id!=='current')historicalSidecars.learningDocuments++;
    let catalogCount=0,materialRows=0,folderRows=0,standaloneRows=0,tombstones=0;
    const parity=[];
    for(const u of users){
      const [state,snapshot]=await db.getAll(u.collection('syncV2').doc('state'),u.collection('snapshots').doc('catalog'));
      if(!state.exists||!snapshot.exists)continue;
      const s=state.data(),c=snapshot.data();
      assert.equal(c.epoch,s.epoch);
      assert.equal(c.highWater,s.catalogRevision);
      for(const key of ['materials','folders','standaloneSubtitles','tombstones'])assert.ok(Array.isArray(c[key]));
      catalogCount++;
      materialRows+=c.materials.length;folderRows+=c.folders.length;
      standaloneRows+=c.standaloneSubtitles.length;tombstones+=c.tombstones.length;
      if(process.env.ELP_RUN_RESTORED_MIGRATION_PLAN!=='1')continue;
      if(process.env.ELP_RUN_ATOMIC_MIGRATION_REHEARSAL==='1'){
        const args={db,uid:u.id,migrationId:'b'.repeat(32)};
        const preview=await previewAtomicMigration(args);
        const result=await activateAtomicMigrationFixture({...args,expectedPlanHash:preview.planHash});
        const paths=['catalog','progress','wordBank'].map(d=>domainPaths(u.id,d));
        const [manifest,...states]=await db.getAll(db.doc(paths[0].manifest),...paths.map(p=>db.doc(p.state)));
        assert.equal(manifest.data().planHash,preview.planHash);
        assert.ok(states.every(d=>d.data().ready&&d.updateTime.isEqual(manifest.updateTime)));
        assert.deepEqual(stable((await db.doc(u.path+'/snapshots/catalog').get()).data()),stable(c));
        assert.equal((await auditPlacement(db,u.id,s.epoch+1,c)).status,'PLACEMENT_VALID');
        parity.push({atomic:result,partitionBytes:preview.proof.partitionBytes,sourceCounts:preview.proof.sourceCounts,identityCount:preview.proof.identityCount});
        continue;
      }
      const generation=s.epoch+1;
      const placement=await auditPlacement(db,u.id,generation,c);
      let repair=null,reconciliation=null,cutover=null;
      if(placement.status==='PLACEMENT_BLOCKED'){
        const preview=await previewPlacementRepair({db,uid:u.id});
        repair={safe:preview.proof.repairs.length,rejected:preview.proof.rejected.length,diagnostics:preview.proof.diagnostics,
          folderConflictDiagnostics:preview.proof.folderConflictDiagnostics};
        if(process.env.ELP_RUN_CANONICAL_RECONCILIATION!=='1'){
          parity.push({...placement,repair});continue;
        }
        const args={db,uid:u.id,generations:{catalog:generation,progress:generation,wordBank:generation},migrationId:'a'.repeat(32)};
        const preview2=await previewCanonicalReconciliation(args);
        reconciliation=await applyCanonicalReconciliation({...args,plan:preview2,expectedPlanHash:preview2.planHash});
        assert.equal((await auditPlacement(db,u.id,generation,c)).status,'PLACEMENT_VALID');
      }
      const plan=await makeMigrationPlan({db,uid:u.id,generations:{catalog:generation,progress:generation,wordBank:generation},partitionCount:4,migrationId:'a'.repeat(32)});
      const parts=plan.documents.filter(d=>d.data.domain==='catalog'&&d.data.snapshot).map(d=>d.data);
      const next=combineCatalogPartitions({uid:u.id,parts,generation,count:4,revision:0});
      const differences={};
      for(const scope of ['materials','folders','standaloneSubtitles']){
        const a=new Map(c[scope].map(v=>[v.id,v])),b=new Map(next[scope].map(v=>[v.id,v]));
        const fields={};let changed=0;
        for(const [id,old] of a){
          const fresh=b.get(id);if(!fresh)continue;
          const keys=[...new Set([...Object.keys(old),...Object.keys(fresh)])].filter(k=>!(scope==='materials'&&k==='revision'));
          const mismatch=keys.filter(k=>!equal(old[k],fresh[k]));
          if(mismatch.length)changed++;
          for(const k of mismatch)fields[k]=(fields[k]??0)+1;
        }
        differences[scope]={missing:[...a.keys()].filter(k=>!b.has(k)).length,extra:[...b.keys()].filter(k=>!a.has(k)).length,changed,fields};
      }
      const keys=v=>new Set(v.map(t=>t.scope+':'+t.id));
      const oldT=keys(c.tombstones),newT=keys(next.tombstones);
      const byScope=rows=>rows.reduce((n,k)=>{const scope=k.split(':')[0];n[scope]=(n[scope]??0)+1;return n;},{});
      differences.tombstones={missing:byScope([...oldT].filter(k=>!newT.has(k))),extra:byScope([...newT].filter(k=>!oldT.has(k)))};
      const assets=await u.collection('mediaAssets').get(),identities=await u.collection('materialIdentities').get(),materials=await u.collection('materials').get();
      const assetMap=new Map(assets.docs.map(d=>[d.id,d.data()])),identityMap=new Map(identities.docs.map(d=>[d.id,d.data()]));
      let assetMismatch=0,identityMismatch=0;
      for(const d of materials.docs){
        const m=d.data(),a=assetMap.get(m.audioAssetId),i=identityMap.get(m.assetSha256);
        if(!a||a.ownerId!==u.id||a.sha256!==m.assetSha256||a.byteLength!==m.byteLength)assetMismatch++;
        if(!i||i.ownerId!==u.id||i.sha256!==m.assetSha256||i.materialId!==d.id)identityMismatch++;
      }
      if(process.env.ELP_RUN_CANONICAL_RECONCILIATION==='1'){
        const args={db,uid:u.id,plan,expectedPlanHash:plan.planHash};
        const staged=await stageMigration(args);
        const backup=await captureRehearsalBackup(args);
        await beginRehearsal({...args,backup});
        await activateRehearsal({...args,backup});
        const rolled=await finishRehearsal({...args,backup,action:'rollback'});
        cutover={staging:staged.status,rollback:rolled.status};
      }
      parity.push({placement,repair,reconciliation,cutover,counts:plan.metadata.counts,partitionBytes:plan.metadata.catalogPartitionBytes,stagedDocumentCount:plan.documents.length,
        sourceCounts:plan.metadata.sourceCounts,assetMismatch,identityMismatch,differences});

    }
    assert.ok(catalogCount>0&&counts.materials>0&&materialRows>0,'Imported V2 Catalog not found');
    console.log(JSON.stringify({status:'RESTORE_READBACK_PASS',counts,historicalSidecars,catalogCount,materialRows,folderRows,standaloneRows,tombstones,parity}));
  }finally{await db.terminate();}
}
main().catch(e=>{console.error('RESTORE_READBACK_FAILED',e.code??e.name, String(e.stack??'').split('\n').filter(line=>line.includes('sync-v3-')||line.includes('catalog-projector')||line.includes('word-bank-snapshot')).slice(0,4).map(line=>line.trim()).join(' | '));process.exitCode=1;});

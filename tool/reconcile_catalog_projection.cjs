'use strict';

// Read-only by default. Repair only canonical, live materials through the
// same transactional projector; never directly replace the account snapshot.
const functionsDir = require('node:path').resolve(__dirname, '../firebase-functions');
const { randomUUID } = require('node:crypto');
const { initializeApp, deleteApp } = require(require.resolve('firebase-admin/app', { paths: [functionsDir] }));
const { getFirestore, FieldValue } = require(require.resolve('firebase-admin/firestore', { paths: [functionsDir] }));
const { createCatalogProjector } = require('../firebase-functions/src/sync_v3/catalog-mutation.cjs');

const arg = name => process.argv.find(v => v.startsWith('--' + name + '='))?.split('=').slice(1).join('=');
const same = (a,b) => JSON.stringify(a) === JSON.stringify(b);
const sorted = a => [...new Set(a)].sort();
async function audit(db, uid) {
  const root = db.collection('users').doc(uid);
  const [snap, state, materials] = await Promise.all([
    root.collection('snapshots').doc('catalog').get(),
    root.collection('syncV2').doc('state').get(),
    root.collection('materials').get(),
  ]);
  if (!snap.exists || !state.exists || !state.data().catalogReady ||
      snap.data().epoch !== state.data().epoch ||
      snap.data().highWater !== state.data().catalogRevision) throw Error('CATALOG_STATE_NOT_READY');
  const catalog = snap.data();
  const entries = new Map(catalog.materials.map(m => [m.id,m]));
  const folderIds = new Set(catalog.folders.map(f=>f.id));
  const candidates=[], blocked=[];
  for (let i=0;i<materials.docs.length;i+=20) {
    const chunk=materials.docs.slice(i,i+20);
    const refs=chunk.flatMap(m=>[
      root.collection('libraryChanges').doc('materialTitle_'+m.id),
      root.collection('libraryChanges').doc('materialFolders_'+m.id),
      m.ref.collection('subtitleTracks').doc('en'),
      m.ref.collection('subtitleTracks').doc('zh'),
      m.ref.collection('learningDocuments').doc('current'),
      root.collection('libraryChanges').doc('materialDeleted_'+m.id),
    ]);
    const docs=await db.getAll(...refs);
    for (let j=0;j<chunk.length;j++) {
      const m=chunk[j], source=m.data(), item=entries.get(m.id);
      const [title, folders, en, zh, learning, deleted]=docs.slice(j*6,j*6+6).map(d=>d.exists?d.data():null);
      if (source.status!=='cloudReady') continue;
      if (deleted) { if(item) blocked.push({id:m.id,reason:'live_material_has_delete_marker'}); continue; }
      if (item && item.sha256!==source.assetSha256) {blocked.push({id:m.id,reason:'material_hash_mismatch'});continue;}
      if (folders && !JSON.parse(folders.value).every(id=>folderIds.has(id))) {blocked.push({id:m.id,reason:'folder_missing'});continue;}
      if (!item && catalog.tombstones.some(t=>t.scope==='materials'&&t.id===m.id)) {blocked.push({id:m.id,reason:'tombstoned_material'});continue;}
      const differences=[];
      if (!item) differences.push('material');
      if (title && item?.displayName!==title.value) differences.push('title');
      if (folders && !same(sorted(item?.folderIds??[]),sorted(JSON.parse(folders.value)))) differences.push('folders');
      for (const track of [en,zh].filter(Boolean)) {
        const t=item?.subtitleTracks.find(x=>x.languageTag===track.languageTag);
        if (!t || ['sha256','byteLength','revision','offsetMs'].some(k=>t[k]!==track[k]) ||
            (t.cueProjection??'original')!==(track.cueProjection??'original')) differences.push('subtitle:'+track.languageTag);
      }
      if (learning && (!item?.learningManifest || ['documentId','sha256','byteLength'].some(k=>item.learningManifest[k]!==learning[k]))) differences.push('learning');
      if (differences.length) candidates.push({id:m.id,differences});
      entries.delete(m.id);
    }
  }
  for (const id of entries.keys()) if (!materials.docs.some(m=>m.id===id)) blocked.push({id,reason:'catalog_without_canonical_material'});
  return {revision:catalog.highWater,sourceCount:materials.size,catalogCount:catalog.materials.length,candidates,blocked};
}
async function main() {
  const uid=arg('uid'), projectId=arg('project'), apply=process.argv.includes('--apply');
  if(!uid||!projectId) throw Error('Require --project and --uid; --apply explicitly enables writes.');
  const app=initializeApp({projectId});
  try {
    const db=getFirestore(app), before=await audit(db,uid);
    console.log(JSON.stringify({mode:apply?'apply':'dry-run',...before}));
    if(!apply) return;
    const project=createCatalogProjector({db,FieldValue});
    for(const candidate of before.candidates) {
      const ref=db.doc('users/'+uid+'/materials/'+candidate.id);
      const doc=await ref.get();
      if(!doc.exists) continue;
      const revision=await project({id:'catalog-reconcile-v2-'+randomUUID(),params:{uid}},
        {scope:'materials',id:candidate.id,operation:'upsert',entity:doc.data()},ref);
      console.log(JSON.stringify({repaired:candidate.id,revision}));
    }
    const after=await audit(db,uid);
    console.log(JSON.stringify({mode:'readback',...after}));
    if(after.candidates.length) process.exitCode=1;
  } finally { await deleteApp(app); }
}
main().catch(err=>{console.error(err.code??err.name,err.message);process.exitCode=1;});

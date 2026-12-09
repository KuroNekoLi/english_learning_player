'use strict';
const {test}=require('node:test');
const assert=require('node:assert/strict');
const {randomUUID,createHash}=require('node:crypto');
const {execFileSync}=require('node:child_process');
const {mkdtemp,readFile,copyFile,rm}=require('node:fs/promises');
const {join}=require('node:path');
const {tmpdir}=require('node:os');
const {pathToFileURL}=require('node:url');
const {buildV3Backfill}=require('../../firebase-functions/sync-v3-backfill.cjs');
const {domainPaths}=require('../../firebase-functions/sync-v3-domain.cjs');
const {routePath}=require('../../firebase-functions/sync-v3-publication-inbox.cjs');
const digest=bytes=>createHash('sha256').update(bytes).digest('hex');
test('compiled CodePilot publisher uses real Storage, Firestore commit, Functions inbox and V3 readback',
 {skip:process.env.ELP_RUN_V3_PUBLISHER_E2E!=='1',timeout:120000},async()=>{
  for(const name of ['FIRESTORE_EMULATOR_HOST','FIREBASE_STORAGE_EMULATOR_HOST'])
    assert.match(process.env[name]??'',/^(127\.0\.0\.1|localhost):\d+$/);
  const cp=process.env.WP37_CODEPILOT_ROOT;
  assert.ok(cp,'Explicit CodePilot source root required');
  const {publishBbcArtifacts}=await import(pathToFileURL(join(cp,'dist/workflows/bbc-firebase-sync.js')).href);
  const {Firestore}=require('@google-cloud/firestore');
  const db=new Firestore({projectId:'demo-elp-wp37'}),uid='publisher-'+randomUUID(),root='users/'+uid+'/';
  const c=domainPaths(uid,'catalog'),video='DemoBbc01AA',materialId='bbc_'+video,fixture=join(cp,'test','fixtures','coordinator-publication');
  const dir=await mkdtemp(join(tmpdir(),'wp37-publisher-'));
  try{
    const media=join(dir,'BBC ['+video+'].m4a'),subtitle=join(dir,'BBC ['+video+'].srt'),learning=join(dir,'BBC ['+video+'].learning.json');
    execFileSync(process.env.FFMPEG_PATH??'ffmpeg',['-nostdin','-hide_banner','-loglevel','error','-f','lavfi','-i','sine=frequency=440:sample_rate=44100:duration=8','-c:a','aac','-b:a','64k','-movflags','+faststart','-y',media]);
    await copyFile(join(fixture,video+'.srt'),subtitle);await copyFile(join(fixture,video+'.learning.json'),learning);
    const [mediaHash,subtitleHash,learningHash]=await Promise.all([media,subtitle,learning].map(async p=>digest(await readFile(p))));
    const rows=[
      {path:'libraryChanges/folderName_root',fields:{schemaVersion:1,ownerId:uid,field:'folderName',entityId:'root',value:'英文學習',revision:1,opId:randomUUID()}},
      {path:'libraryChanges/folderName_news',fields:{schemaVersion:1,ownerId:uid,field:'folderName',entityId:'news',value:'國際局勢與戰爭',revision:1,opId:randomUUID()}},
      {path:'libraryChanges/folderParent_news',fields:{schemaVersion:1,ownerId:uid,field:'folderParent',entityId:'news',value:'root',revision:1,opId:randomUUID()}}
    ];
    const built=await buildV3Backfill({uid,generations:{catalog:2,progress:3,wordBank:4},sourceRows:rows,wordBaselineId:'a'.repeat(32)});
    const seed=db.batch();
    for(const d of built.documents)seed.create(db.doc(d.path),d.path.endsWith('State')?{...d.data,ready:true}:d.data);
    seed.create(db.doc(c.manifest),{protocolVersion:3,status:'ACTIVE'});
    for(const row of rows)seed.create(db.doc(root+row.path),row.fields);
    await seed.commit();
    const storageBase='http://'+process.env.FIREBASE_STORAGE_EMULATOR_HOST,firestoreBase='http://'+process.env.FIRESTORE_EMULATOR_HOST;
    let seenBefore=false,seenAfter=false;
    const result=await publishBbcArtifacts({
      video_id:video,title:'Synthetic BBC publication',category:'國際局勢與戰爭',media_path:media,subtitle_path:subtitle,learning_content_path:learning,
      media_hash:mediaHash,subtitle_hash:subtitleHash,learning_content_hash:learningHash,quality_review_status:'PASSED',
      checkpoint_json:JSON.stringify({quality_gate:{subtitle_reviewed:true,learning_reviewed:true,content_validation:true}})
    },{
      target:{project:'demo-elp-wp37',bucket:'demo-elp-wp37.appspot.com',uid,firestoreBase,storageApiBase:storageBase+'/storage/v1',storageUploadBase:storageBase},
      catalogProtocol:3,requireCategory:true,publisherIdentity:{service:'local-fixture',publication_id:'fixture-pub',generation:1},
      // Standard emulator-only identity, not a production credential.
      credentialProvider:()=> 'owner',
      artifactProvider:{root:dir,resolve:async()=>({media_path:media,subtitle_path:subtitle,learning_content_path:learning})},
      hooks:{
        beforeFirestoreCommit:async()=>{
          assert.equal((await db.doc(root+'publicationGenerations/'+materialId).get()).exists,true);
          assert.equal((await db.doc(root+'materials/'+materialId).get()).exists,false);
          assert.equal((await db.collection(root+'publicationProjectionInbox').get()).size,0);
          seenBefore=true;
        },
        afterFirestoreCommit:async()=>{
          const page=await db.collection(root+'publicationProjectionInbox').get();
          assert.equal(page.size,1);
          for(const path of page.docs[0].data().sourcePaths){
            const source=await db.doc(root+path).get(),route=await db.doc(routePath(uid,path)).get();
            assert.ok(source.exists&&route.exists&&source.updateTime.isEqual(route.updateTime));
          }
          seenAfter=true;
        }
      }
    });
    assert.ok(seenBefore&&seenAfter);
    assert.equal(result.firebase_sync_status,'VERIFIED');
    assert.ok(result.readback.catalog_projection);
    assert.deepEqual(result.uploaded.sort(),['learning_content','media','subtitle']);
    assert.equal((await db.doc(root+'syncV2/state').get()).exists,false);
    const page=await db.collection(root+'publicationProjectionInbox').get();
    assert.equal(page.docs[0].data().status,'COMPLETED');
    assert.equal((await db.doc(c.state).get()).data().revision,1);
  }finally{await db.terminate();await rm(dir,{recursive:true,force:true});}
});

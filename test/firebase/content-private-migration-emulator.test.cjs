'use strict';
const test=require('node:test'),assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const {createHash}=require('node:crypto');
const {pathToFileURL}=require('node:url');
const {initializeApp,deleteApp}=require('firebase-admin/app');
const {getFirestore}=require('firebase-admin/firestore');
const {getStorage}=require('firebase-admin/storage');
const {preparePrivateMigration,stagePrivateMigration}=require('../../firebase-functions/src/content/content-private-migration.cjs');
const {installFence}=require('../../firebase-functions/src/content/content-publication-fence.cjs');
const {searchVocabulary}=require('../../firebase-functions/src/content/vocabulary-query.cjs');
const {resolveVocabularySegment}=require('../../firebase-functions/src/content/vocabulary-segment.cjs');
const {createContentStorage}=require('../../firebase-functions/src/content/content-storage.cjs');
const projectId='demo-elp-content-vnext',uid='legacy-alice',materialId='legacy-lesson',root='users/'+uid+'/',materialPath=root+'materials/'+materialId;
for(const k of ['FIRESTORE_EMULATOR_HOST','FIREBASE_STORAGE_EMULATOR_HOST']){
 if(!/^127\.0\.0\.1:\d+$/.test(process.env[k]||'')||process.env.GCLOUD_PROJECT!==projectId)throw Error('DEMO_EMULATOR_REQUIRED');
}
const hash=v=>createHash('sha256').update(v).digest('hex');
const transcript=Buffer.from("1\n00:00:01,000 --> 00:00:03,000\nInflation increases. Inflation.\n\u901a\u8ca8\u81a8\u8139\n\n2\n00:00:03,000 --> 00:00:05,000\nThe economy increased. Don't stop.\n\u7d93\u6fdf ABC\n");
const audio=Buffer.from('synthetic audio fixture; not playable'),learning=Buffer.from('{"schemaVersion":1,"fixture":true}');
let app,db,bucket,buildCandidate;
test.before(async()=>{
 const cp=process.env.WP37_CODEPILOT_ROOT;
 assert.ok(cp);
 ({prepareContentCandidate:buildCandidate}=await import(pathToFileURL(path.join(cp,'dist/publisher/content-candidate.js')).href));
 app=initializeApp({projectId,storageBucket:projectId+'.appspot.com'},'private-migration-fixture');
 db=getFirestore(app);bucket=getStorage(app).bucket();
});
test.after(async()=>{if(app)await deleteApp(app);});
const sourceRows=()=>{
 const base={schemaVersion:1,ownerId:uid,materialId};
 const assetId='legacy-asset',audioHash=hash(audio),audioPath=root+'assets/'+assetId+'/'+audioHash;
 const subHash=hash(transcript),subPath=root+'subtitles/'+materialId+'/'+subHash;
 const learnHash=hash(learning),learnPath=root+'learning/'+materialId+'/current';
 const sub={...base,sha256:subHash,byteLength:transcript.length,revision:1,offsetMs:0,cueProjection:'bilingual',storagePath:subPath};
 return [[materialPath,{...base,title:'Legacy lesson',status:'cloudReady',audioAssetId:assetId,assetSha256:audioHash,byteLength:audio.length,mediaType:'audio/mp4',storagePath:audioPath}],
 [root+'mediaAssets/'+assetId,{schemaVersion:1,ownerId:uid,assetId,sha256:audioHash,byteLength:audio.length,mediaType:'audio/mp4',storagePath:audioPath}],
 [root+'materialIdentities/'+audioHash,{...base,sha256:audioHash}],
 [materialPath+'/subtitleTracks/en',{...sub,languageTag:'en'}],
 [materialPath+'/subtitleTracks/zh',{...sub,languageTag:'zh-TW'}],
 [materialPath+'/learningDocuments/current',{...base,documentId:'learning-fixture',sha256:learnHash,byteLength:learning.length,storagePath:learnPath}],
 [root+'libraryChanges/materialTitle_'+materialId,{schemaVersion:1,ownerId:uid,field:'materialTitle',entityId:materialId,value:'Renamed lesson',revision:1,opId:'rename-fixture'}],
 [root+'wordBank/inflation',{payload:'fixture-word-intent',revision:2,opId:'word-fixture'}],
 [root+'progress/'+materialId,{positionMs:1234,revision:1}],
 [root+'libraryChanges/materialDeleted_other',{field:'materialDeleted',entityId:'other',value:'true',revision:2}]];
};
const input=()=>({uid,materialId,buildCandidate});
function opts(plan,epoch,expectedGeneration,generation){
 const targetFence={epoch,operationId:'migration-'+epoch,expectedGeneration,generation,expiresAtMs:Date.now()+600000,action:'publish',releaseId:plan.ref.releaseId,manifestSha256:plan.bundle.manifestSha256};
 return {targetFence,expectedGeneration,generation,authorize:async()=>true};
}
test('legacy private migration uses deterministic release, preserves source records, rejects stale source and resumes',async()=>{
 const rows=sourceRows();
 const batch=db.batch();for(const [p,data] of rows)batch.set(db.doc(p),data);await batch.commit();
 for(const [p,bytes] of [[rows[0][1].storagePath,audio],[rows[3][1].storagePath,transcript],[rows[5][1].storagePath,learning]])await bucket.file(p).save(bytes,{resumable:false});
 const plan=await preparePrivateMigration(db,bucket,input());
 assert.equal(plan.ref.scope,'private');
 assert.equal(plan.manifest.title,'Renamed lesson');
 assert.equal(plan.manifest.artifacts.length,4);
 assert.deepEqual((await preparePrivateMigration(db,bucket,input())).bundle,plan.bundle);
 assert.equal((await db.doc(root+'privateMaterials/'+materialId).get()).exists,false);
 // Changed title after preparation must prevent final activation.
 const titlePath=rows[6][0];
 await db.doc(titlePath).update({value:'Changed during migration',revision:2});
 const stale=opts(plan,1,0,1);await installFence(db,plan.ref,stale.targetFence);
 const stagedPrefix=root+'contentArtifacts/'+materialId+'/';
 await assert.rejects(()=>stagePrivateMigration(db,bucket,plan,stale),/MIGRATION_SOURCE_CHANGED/);
 assert.equal((await db.doc(root+'privateMaterials/'+materialId).get()).exists,false);
 assert.equal((await bucket.getFiles({prefix:stagedPrefix}))[0].length,0);
 const current=await preparePrivateMigration(db,bucket,input());
 assert.notEqual(current.ref.releaseId,plan.ref.releaseId);
 const valid=opts(current,2,0,1);
 await assert.rejects(()=>stagePrivateMigration(db,bucket,current,valid),/FENCE_REJECTED/);
 assert.equal((await bucket.getFiles({prefix:stagedPrefix}))[0].length,0);
 await installFence(db,current.ref,valid.targetFence);
 let authorizations=0;
 await assert.rejects(()=>stagePrivateMigration(db,bucket,current,{...valid,authorize:async()=>{
  if(++authorizations===4)await db.doc(titlePath).update({value:'Changed just before activation',revision:3});
  return true;
 }}),/MIGRATION_SOURCE_CHANGED/);
 assert.equal(authorizations,4);
 assert.equal((await db.doc(root+'privateMaterials/'+materialId).get()).exists,false);
 const ready=await preparePrivateMigration(db,bucket,input());
 const accepted=opts(ready,3,0,1);
 await installFence(db,ready.ref,accepted.targetFence);
 const before=await db.getAll(...rows.map(([p])=>db.doc(p)));
 await stagePrivateMigration(db,bucket,ready,accepted);
 await stagePrivateMigration(db,bucket,ready,accepted);
 const after=await db.getAll(...rows.map(([p])=>db.doc(p)));
 assert.ok(after.every((s,i)=>s.updateTime.isEqual(before[i].updateTime)));
 assert.deepEqual(after.map(s=>s.data()),before.map(s=>s.data()));
 const result=await searchVocabulary(db,{uid},{word:'inflation',scope:'private'});
 assert.equal(result.matches.length,1);
 assert.equal(result.matches[0].content.releaseId,ready.ref.releaseId);
 const q=result.matches[0],segment=await resolveVocabularySegment(db,{uid},{content:q.content,transcriptSha256:q.transcriptSha256,segmentId:q.postings[0].segmentId},createContentStorage(bucket).read);
 assert.equal(segment.english,'Inflation increases. Inflation.');
 const {resolveVocabularyAudio}=require('../../firebase-functions/src/content/vocabulary-segment.cjs');
 const headRef=db.doc(root+'privateMaterials/'+materialId);
 const head=(await headRef.get()).data(),receipt=head.verifiedArtifacts.find(x=>x.slot==='audio');
 const audioPath=root+'contentArtifacts/'+materialId+'/'+hash(audio);
 assert.equal(receipt.generation,String((await bucket.file(audioPath).getMetadata())[0].generation));
 const request={content:q.content,transcriptSha256:q.transcriptSha256,segmentId:q.postings[0].segmentId};
 let signs=0;
 const signRead=async(a,expires)=>{
  signs++;assert.equal(a.objectPath,audioPath);assert.equal(a.objectGeneration,receipt.generation);
  assert.equal(a.sha256,hash(audio));assert.equal(expires,121000);
  return 'https://storage.googleapis.com/fixture/audio?generation='+a.objectGeneration;
 };
 const playback={loadArtifact:createContentStorage(bucket).read,signRead,clock:()=>1000};
 const sound=await resolveVocabularyAudio(db,{uid},request,playback);
 assert.equal(sound.startMs,1000);assert.equal(sound.endMs,3000);assert.equal(sound.expiresAtMs,121000);
 assert.equal(sound.audioSha256,hash(audio));
 await assert.rejects(()=>resolveVocabularyAudio(db,{uid:'legacy-bob'},request,playback),/ACCESS_DENIED/);
 await assert.rejects(()=>resolveVocabularyAudio(db,{uid},{...request,content:{...request.content,releaseId:'old-release'}},playback),/NOT_CURRENT/);
 assert.equal(signs,1);
 await headRef.update({verifiedArtifacts:[]});
 await assert.rejects(()=>resolveVocabularyAudio(db,{uid},request,playback),/AUDIO_UNVERIFIED/);
 await headRef.set(head);
 await assert.rejects(()=>resolveVocabularyAudio(db,{uid},request,{...playback,signRead:async a=>'https://storage.googleapis.com/fixture/audio?generation=999'}),/AUDIO_UNVERIFIED/);
 await assert.rejects(()=>resolveVocabularyAudio(db,{uid},request,{...playback,signRead:async a=>{
   await headRef.update({generation:2,releaseId:null});return 'https://storage.googleapis.com/fixture/audio?generation='+a.objectGeneration;
 }}),/NOT_CURRENT/);
 await headRef.set(head);
 console.log('VOCABULARY_AUDIO_GENERATION_AUTHORIZATION_PASS');

 assert.equal((await searchVocabulary(db,{uid:'legacy-bob'},{word:'inflation',scope:'private'})).matches.length,0);
 // Original objects remain unchanged.
 for(const [p,bytes] of [[rows[0][1].storagePath,audio],[rows[3][1].storagePath,transcript],[rows[5][1].storagePath,learning]])assert.deepEqual((await bucket.file(p).download())[0],bytes);
 await db.doc(materialPath+'/subtitleTracks/zh').update({offsetMs:100});
 await assert.rejects(()=>preparePrivateMigration(db,bucket,input()),/MIGRATION_TRANSCRIPT_UNSUPPORTED/);
 await db.doc(materialPath+'/subtitleTracks/zh').update({offsetMs:0});
 await bucket.file(rows[3][1].storagePath).save(Buffer.alloc(transcript.length),{resumable:false});
 await assert.rejects(()=>preparePrivateMigration(db,bucket,input()),/MIGRATION_SOURCE_BYTES_MISMATCH/);
 await db.doc(root+'libraryChanges/materialDeleted_'+materialId).set({field:'materialDeleted',entityId:materialId,value:'true'});
 await assert.rejects(()=>preparePrivateMigration(db,bucket,input()),/MIGRATION_TOMBSTONED/);
 console.log('PRIVATE_MIGRATION_SOURCE_PARITY_PASS');
});

test('Coordinator private projection verifies legacy readback, revokes fence, and refuses deleted source',async()=>{
 const {createPrivateProjection}=require('../../firebase-functions/src/content/content-private-projection.cjs');
 const nextUid='projection-alice',nextMaterial='projection-lesson';
 const mapped=sourceRows().map(([p,v])=>[p.replaceAll(uid,nextUid).replaceAll(materialId,nextMaterial),
  JSON.parse(JSON.stringify(v).replaceAll(uid,nextUid).replaceAll(materialId,nextMaterial))]);
 const batch=db.batch();for(const [p,v] of mapped)batch.set(db.doc(p),v);await batch.commit();
 for(const [p,bytes] of [[mapped[0][1].storagePath,audio],[mapped[3][1].storagePath,transcript],[mapped[5][1].storagePath,learning]])await bucket.file(p).save(bytes,{resumable:false});
 const target={project:projectId,bucket:bucket.name,uid:nextUid,material_id:nextMaterial};
 const readback={media:hash(audio),subtitle:hash(transcript),learning_content:hash(learning)};
 const now=Date.now(),claim={publicationId:'bridge-pub',publicationGeneration:1,executionAttempt:1,
   ownerId:nextUid,materialId:nextMaterial,leaseUntilMs:now+120000,state:'PUBLISHING'};
 const run=createPrivateProjection({db,bucket,project:projectId,buildCandidate});
 const head=db.doc('users/'+nextUid+'/privateMaterials/'+nextMaterial);
 await assert.rejects(()=>run({target,readback:{...readback,learning_content:'0'.repeat(64)},readClaim:()=>claim}),/PROJECTION_READBACK_MISMATCH/);
 assert.equal((await head.get()).exists,false);
 let probes=0;
 const receipt=await run({target,readback,readClaim:async()=>{probes++;return claim;}});
 assert.ok(probes>=4,'async live lease verified throughout publication');
 assert.equal(receipt.scope,'private');assert.equal(receipt.generation,1);
 assert.equal((await head.collection('publicationControl').doc('fence').get()).data().active,false);
 assert.equal((await head.get()).data().legacySourceVersions.length,8);
 const matches=await searchVocabulary(db,{uid:nextUid},{word:'inflation',scope:'private'});
 assert.equal(matches.matches.length,1);
 const q=matches.matches[0],request={content:q.content,transcriptSha256:q.transcriptSha256,segmentId:q.postings[0].segmentId};
 assert.equal((await resolveVocabularySegment(db,{uid:nextUid},request,createContentStorage(bucket).read)).english,'Inflation increases. Inflation.');
 // Deletion of the old source cannot keep serving the copied sentence/audio.
 await db.doc('users/'+nextUid+'/libraryChanges/materialDeleted_'+nextMaterial).set({field:'materialDeleted',entityId:nextMaterial,value:'true'});
 let loads=0;
 await assert.rejects(()=>resolveVocabularySegment(db,{uid:nextUid},request,async()=>{loads++;return transcript}),/NOT_CURRENT/);
 assert.equal(loads,0);
 await assert.rejects(()=>run({target,readback,readClaim:()=>({...claim,executionAttempt:2})}),/MIGRATION_TOMBSTONED/);
 console.log('COORDINATOR_PRIVATE_PROJECTION_SOURCE_GUARD_PASS');
});

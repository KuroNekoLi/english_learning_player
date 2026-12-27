'use strict';
const {test}=require('node:test');
const assert=require('node:assert/strict');
const {randomUUID,createHash}=require('node:crypto');
const {execFileSync}=require('node:child_process');
const {mkdtemp,readFile,copyFile,rm}=require('node:fs/promises');
const {setTimeout:delay}=require('node:timers/promises');
const {join}=require('node:path');
const {tmpdir}=require('node:os');
const {pathToFileURL}=require('node:url');
const {buildV3Backfill}=require('../../tool/migrations/sync_v3/sync-v3-backfill.cjs');
const {domainPaths}=require('../../firebase-functions/src/sync_v3/domain.cjs');
const {routePath}=require('../../firebase-functions/src/sync_v3/publication-inbox.cjs');
const {partitionIndex,partitionPath}=require('../../firebase-functions/src/sync_v3/catalog-partitions.cjs');
const digest=bytes=>createHash('sha256').update(bytes).digest('hex');
for(const lane of ['manual','scheduled'])test(lane+' CodePilot publisher uses real Storage, Firestore commit, Functions inbox and V3 readback',
 {skip:process.env.ELP_RUN_V3_PUBLISHER_E2E!=='1',timeout:160000},async()=>{
  for(const name of ['FIRESTORE_EMULATOR_HOST','FIREBASE_STORAGE_EMULATOR_HOST'])
    assert.match(process.env[name]??'',/^(127\.0\.0\.1|localhost):\d+$/);
  const cp=process.env.WP37_CODEPILOT_ROOT;
  assert.ok(cp,'Explicit CodePilot source root required');
  const importCodePilot=path=>import(pathToFileURL(join(cp,'dist',path)).href);
  const {publishBbcArtifacts,FirebaseOwnerClient,canonicalLearningPublication}=await importCodePilot('workflows/bbc-firebase-sync.js');
  const {Firestore,FieldValue}=require('@google-cloud/firestore');
  const db=new Firestore({projectId:'demo-elp-wp37'}),uid='publisher-'+randomUUID(),root='users/'+uid+'/';
  const c=domainPaths(uid,'catalog'),video='DemoBbc01AA',materialId='bbc_'+video,fixture=join(cp,'test','fixtures','coordinator-publication');
  const dir=await mkdtemp(join(tmpdir(),'wp37-publisher-'));
  let app,readerEnvironment,coordinator;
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
    const target={project:'demo-elp-wp37',bucket:'demo-elp-wp37.appspot.com',uid,firestoreBase,storageApiBase:storageBase+'/storage/v1',storageUploadBase:storageBase};
    let seenBefore=false,seenAfter=false,scheduledOptions={},decision,bucket;
    const job={
      video_id:video,title:'Synthetic BBC publication',category:'國際局勢與戰爭',media_path:media,subtitle_path:subtitle,learning_content_path:learning,
      media_hash:mediaHash,subtitle_hash:subtitleHash,learning_content_hash:learningHash,quality_review_status:'PASSED',
      checkpoint_json:JSON.stringify({quality_gate:{subtitle_reviewed:true,learning_reviewed:true,content_validation:true}})
    };
    const publicationContext={
      target,catalogProtocol:3,requireCategory:true,credentialProvider:()=> 'owner',
      artifactProvider:{root:dir,resolve:async()=>({media_path:media,subtitle_path:subtitle,learning_content_path:learning})},
    };
    if(lane==='scheduled'){
      const {initializeApp}=require('firebase-admin/app'),{getStorage}=require('firebase-admin/storage');
      const {initializeTestEnvironment,assertFails}=require('@firebase/rules-unit-testing');
      const {doc,getDoc}=require('firebase/firestore');
      const {ref,getBytes}=require('firebase/storage');
      const {openScheduledPublication}=await importCodePilot('publisher/scheduled-publication.js');
      const {CATALOG_PROTOCOL_3_DIGEST}=await importCodePilot('publisher/catalog-contract.js');
      const {p41Scope}=await importCodePilot('coordinator/staging-scope.js');
      const {commandDigest,dayWindow,taipeiBusinessDate}=await importCodePilot('coordinator/schedule-policy.js');
      const {prepareContentCandidate}=await importCodePilot('publisher/content-candidate.js');
      const {createPrivateProjection}=require('../../firebase-functions/src/content/content-private-projection.cjs');
      app=initializeApp({projectId:target.project,storageBucket:target.bucket},uid);
      bucket=getStorage(app).bucket();
      const api=new FirebaseOwnerClient(target,'owner');
      const authority=openScheduledPublication(api,target);
      const sourceEpoch='p41-local-0123456789ab',qualityDigest=digest('fixture-quality');
      const manifest=Buffer.from(JSON.stringify({schema:'validated-elp-artifact-v1',video_id:video,
        hashes:{media:mediaHash,subtitle:subtitleHash,learning_content:learningHash}}));
      const canonical=canonicalLearningPublication(await readFile(learning),learningHash);
      const bytes=[await readFile(media),await readFile(subtitle),await readFile(learning),canonical.bytes,manifest];
      const objects=['media','subtitle','reviewedLearning','canonicalLearning','manifest'].map((role,i)=>
        ({role,key:digest(bytes[i]),sha256:digest(bytes[i]),generation:1,sizeBytes:bytes[i].length}));
      const receipt=Buffer.from(JSON.stringify({kind:'p41-private-candidate',scope:p41Scope(sourceEpoch),
        jobId:'fixture-job',manifestSha:digest(manifest),qualityDigest,objects}));
      const vault=new Map([...bytes,receipt].map(b=>[digest(b),b]));
      const pins={sourceEpoch,jobId:'fixture-job',receiptKey:digest(receipt),binding:{
        publicationId:'fixture-pub',generation:1,videoId:video,manifestHash:digest(manifest),mediaHash,subtitleHash,
        learningHash,catalogProtocol:3,catalogHash:CATALOG_PROTOCOL_3_DIGEST,publisherContract:'fixture',
        qualityReceiptId:'fixture-receipt',qualityDigest,target:{project:target.project,bucket:target.bucket,ownerUid:uid,database:'(default)'}}};
      const prepared=await authority.prepare(pins,key=>vault.get(key));
      const [privateMetadata]=await bucket.file('private-candidates/sha256/'+mediaHash).getMetadata();
      assert.ok(/^\d+$/.test(String(privateMetadata.generation)));
      assert.equal(digest((await bucket.file('private-candidates/sha256/'+mediaHash,
        {generation:privateMetadata.generation}).download())[0]),mediaHash);
      const privateUrl=storageBase+'/v0/b/'+target.bucket+'/o/'+encodeURIComponent('private-candidates/sha256/'+mediaHash)+'?alt=media';
      assert.ok([401,403].includes((await fetch(privateUrl)).status));
      assert.equal((await db.doc(root+'materials/'+materialId).get()).exists,false);
      readerEnvironment=await initializeTestEnvironment({projectId:target.project,
        firestore:{host:'127.0.0.1',port:Number(new URL(firestoreBase).port)},
        storage:{host:'127.0.0.1',port:Number(new URL(storageBase).port)}});
      const owner=readerEnvironment.authenticatedContext(uid);
      assert.equal((await getDoc(doc(owner.firestore(),root+'materials/'+materialId))).exists(),false);
      await assertFails(getBytes(ref(owner.storage('gs://'+target.bucket),'private-candidates/sha256/'+mediaHash)));
      const day=taipeiBusinessDate(Date.now()),{startMs:start,deadlineMs:end}=dayWindow(day);
      const authorize=async (candidate,date,from,to,permit)=>
        authority.replaceAuthority({grantRevision:1,active:true,canceled:false,manualDemand:false,run:'fixture-run',
          day:date,due:from,deadline:to,leaseOwner:'fixture-worker',fence:1,leaseUntil:to,permit,
          publication:candidate.binding.publicationId,permitUntil:to,candidateBinding:commandDigest(candidate)},await authority.version());
      assert.equal(prepared.bindingDigest,commandDigest(pins));
      const projectSharedContent=createPrivateProjection({db,bucket,project:target.project,buildCandidate:prepareContentCandidate});
      const scheduledPublish=async publication=>publishBbcArtifacts(job,{...publicationContext,
        publisherIdentity:{service:'local-fixture',publication_id:publication,generation:1},
        scheduledPublication:publication,projectSharedContent});
      await assert.rejects(scheduledPublish('no-decision'),/P422_SCHEDULED_PROJECTION_REFUSED/);
      if(process.env.ELP_RUN_V3_COORDINATOR==='1'){
        const {openScheduledCoordinator}=require('./scheduled-coordinator-fixture.cjs');
        coordinator=await openScheduledCoordinator({cp,dir,target,epoch:sourceEpoch});
        const grant={type:'GRANT'},commandKey='fixture-grant';
        const source={videoId:video,channelId:'fixture-channel',publishedAtMs:start,
          precision:'ACTUAL',provenanceVerified:true,playback:'VOD'};
        const bind=run=>({type:'BIND',run,day,startMinute:0,pins,source});
        const lease=async()=>{
          const assigned=await coordinator.command({type:'LEASE',owner:coordinator.owner,until:end-1});
          await coordinator.command({type:'PERMIT',fence:assigned.fence,until:end-1});
          return assigned.fence;
        };
        coordinator.loseACK('scheduledPublicationCommands');
        const first=await coordinator.command(grant,{key:commandKey,expected:0});
        assert.deepEqual(await coordinator.command(grant,{key:commandKey,expected:0}),first);
        await coordinator.command({type:'REVOKE'},{key:commandKey,expected:0,error:'PUBLICATION_COMMAND_CONFLICT'});
        const raceVideo='RaceDemo01A';
        const raceManifest=Buffer.from(JSON.stringify({...JSON.parse(manifest),video_id:raceVideo}));
        const raceManifestSha=digest(raceManifest);
        const raceObjects=objects.map(item=>item.role==="manifest"?
          {...item,key:raceManifestSha,sha256:raceManifestSha,sizeBytes:raceManifest.length}:item);
        const raceReceipt=Buffer.from(JSON.stringify({...JSON.parse(receipt),manifestSha:raceManifestSha,objects:raceObjects}));
        const racePins={...pins,receiptKey:digest(raceReceipt),binding:{...pins.binding,videoId:raceVideo,
          publicationId:'fixture-cancel-race',manifestHash:raceManifestSha}};
        for(const value of [raceManifest,raceReceipt])vault.set(digest(value),value);
        await authority.prepare(racePins,key=>vault.get(key));
        await coordinator.command({...bind('fixture-in-flight'),pins:racePins,source:{...source,videoId:raceVideo}});
        const racedFence=await lease();
        coordinator.beforeDecisionCAS(()=>coordinator.measured('cancel-before-decision',
          ()=>coordinator.command({type:'CANCEL',run:'fixture-in-flight'})));
        assert.deepEqual(await coordinator.dispatch('fixture-cancel-race',racedFence),{status:'UNKNOWN'});
        assert.deepEqual(await authority.reconcile('fixture-cancel-race'),{status:'UNKNOWN'});
        assert.equal((await db.doc(root+'publicationGenerations/bbc_'+raceVideo).get()).exists,false);
        await coordinator.command(bind('fixture-canceled-run'));
        const stale=await lease();
        await coordinator.command({type:'REVOKE'});
        await coordinator.dispatch('fixture-pub',stale,'P422_AUTHORITY_REFUSED');
        await coordinator.command(grant);
        await coordinator.command({type:'PERMIT',fence:stale,until:end-1});
        await coordinator.command({type:'MANUAL_DEMAND',pending:true});
        await coordinator.dispatch('fixture-pub',stale,'P422_AUTHORITY_REFUSED');
        await coordinator.command({type:'MANUAL_DEMAND',pending:false});
        await coordinator.command({type:'FENCE',fence:stale});
        await coordinator.dispatch('fixture-pub',stale,'P422_AUTHORITY_REFUSED');
        await coordinator.command({type:'CANCEL',run:'fixture-canceled-run'});
        await coordinator.dispatch('fixture-pub',stale,'P422_AUTHORITY_REFUSED');
        await coordinator.command(bind('fixture-canceled-run'),{error:'PUBLICATION_RUN_BINDING_INVALID'});
        await coordinator.command(bind('fixture-active-run'));
        const current=await lease();
        coordinator.loseACK('scheduledPublicationDecisions');
        assert.deepEqual(await coordinator.measured('publication-decision',()=>coordinator.dispatch('fixture-pub',current)),{status:'UNKNOWN'});
        decision=await coordinator.measured('decision-ack-recovery',()=>coordinator.dispatch('fixture-pub',current));
        await coordinator.measured('cancel-after-decision',()=>coordinator.command({type:'CANCEL',run:'fixture-active-run'}));
        assert.deepEqual(await coordinator.dispatch('fixture-pub',current),decision);
        console.info(JSON.stringify({event:'p425_coordinator_publication_budget',...coordinator.meter()}));
      }else{
        const expired={...pins,binding:{...pins.binding,publicationId:'expired-pub'}};
        await authority.prepare(expired,key=>vault.get(key));
        await authorize(expired,taipeiBusinessDate(start-1),start-86_400_000,start,'expired-permit');
        assert.deepEqual(await (await authority.reserve(expired))(),{status:'INVALID'});
        await assert.rejects(scheduledPublish('expired-pub'),/P422_SCHEDULED_PROJECTION_REFUSED/);
        await authorize(pins,day,start,end,'fixture-permit');
        const send=await authority.reserve(pins);
        decision=await send();
        await assert.rejects(send,/PERMIT_CONSUMED/);
      }
      assert.equal(decision.status,'VALID');
      assert.deepEqual(decision.pointer,decision.debit);
      assert.deepEqual(await openScheduledPublication(new FirebaseOwnerClient(target,'owner'),target).reconcile('fixture-pub'),decision);
      assert.equal((await db.doc(root+'materials/'+materialId).get()).exists,false);
      scheduledOptions={scheduledPublication:'fixture-pub',projectSharedContent};
      await assert.rejects(publishBbcArtifacts(job,{...publicationContext,
        publisherIdentity:{service:'local-fixture',publication_id:'manual-loser',generation:1}}),/P422_PROJECTION_LANE_CONFLICT/);
      assert.deepEqual((await bucket.getFiles({prefix:root+'assets/'}))[0],[]);
    }
    const result=await publishBbcArtifacts(job,{
      ...publicationContext,...scheduledOptions,
      publisherIdentity:{service:'local-fixture',publication_id:'fixture-pub',generation:1},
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
          if(process.env.ELP_RUN_V3_DIRECT_INBOX==='1'){
            const {createPublicationInboxWorker}=require('../../firebase-functions/src/sync_v3/publication-inbox.cjs');
            const {createV3CatalogProjector}=require('../../firebase-functions/src/sync_v3/catalog.cjs');
            const projectCatalog=createV3CatalogProjector({db,FieldValue});
            const inbox=createPublicationInboxWorker({db,FieldValue,projectCatalog});
            assert.equal((await inbox.process(uid,page.docs[0].id)).status,'COMPLETED');
            assert.equal((await inbox.process(uid,page.docs[0].id)).status,'COMPLETED');
          }
        }
      }
    });
    assert.ok(seenBefore&&seenAfter);
    assert.equal(result.firebase_sync_status,'VERIFIED');
    assert.ok(result.readback.catalog_projection);
    assert.deepEqual(result.uploaded.sort(),['learning_content','media','subtitle']);
    assert.equal((await db.doc(root+'syncV2/state').get()).exists,false);
    const page=await db.collection(root+'publicationProjectionInbox').get();
    const inbox=page.docs[0],completed=inbox.data(),state=await db.doc(c.state).get();
    assert.equal(completed.status,'COMPLETED');
    assert.equal(state.data().revision,1);
    if(process.env.ELP_RUN_V3_DIRECT_INBOX!=='1'){
      const {generation,partitionCount}=state.data();
      const index=partitionIndex('materials',materialId,partitionCount);
      const part=db.doc(partitionPath(uid,generation,index,partitionCount));
      const receipt=db.doc(c.receipt('publication:'+inbox.id));
      const [beforePart,beforeReceipt]=await Promise.all([part.get(),receipt.get()]);
      assert.ok(beforePart.data().snapshot.materials.some(row=>row.id===materialId));
      assert.equal(beforeReceipt.data().sequence,completed.projectionSequence);
      // A fresh onCreate notification for the same semantic event reaches the
      // actual Functions trigger. Keep the durable projector receipt intact.
      const {completedAt,projectionSequence,projectionGeneration,leaseToken,...payload}=completed;
      await inbox.ref.delete();
      await inbox.ref.create({...payload,status:'PENDING',attempts:0,dueAtMs:0});
      const cutoff=Date.now()+10_000;
      let replayed;
      do{
        await delay(200);
        replayed=(await inbox.ref.get()).data();
      }while(replayed?.status!=='COMPLETED'&&Date.now()<cutoff);
      assert.equal(replayed?.status,'COMPLETED');
      assert.equal(replayed.projectionSequence,projectionSequence);
      assert.equal(replayed.projectionGeneration,projectionGeneration);
      const [afterState,afterPart,afterReceipt]=await Promise.all([db.doc(c.state).get(),part.get(),receipt.get()]);
      assert.ok(afterState.updateTime.isEqual(state.updateTime));
      assert.ok(afterPart.updateTime.isEqual(beforePart.updateTime));
      assert.ok(afterReceipt.updateTime.isEqual(beforeReceipt.updateTime));
    }
    if(decision){
      const {assertFails}=require('@firebase/rules-unit-testing');
      const {doc,getDoc}=require('firebase/firestore');
      const {ref,getBytes}=require('firebase/storage');
      const {createMaterialTextReader}=require('../../firebase-functions/src/media/material-text-reader.cjs');
      const {createMediaPlaybackHandler,verifiedMediaPath}=require('../../firebase-functions/src/media/media-playback.cjs');
      const {searchVocabulary}=require('../../firebase-functions/src/content/vocabulary-query.cjs');
      const {resolveVocabularyAudio,resolveVocabularySegment}=require('../../firebase-functions/src/content/vocabulary-segment.cjs');
      const {removeCandidate}=require('../../firebase-functions/src/content/content-vnext.cjs');
      const {createContentStorage}=require('../../firebase-functions/src/content/content-storage.cjs');
      const head=await db.doc(root+'privateMaterials/'+materialId).get();
      assert.equal(head.data().scheduledDecisionId,decision.pointer.decisionId);
      const owner=readerEnvironment.authenticatedContext(uid);
      const foreign=readerEnvironment.authenticatedContext('foreign-owner');
      const material=(await getDoc(doc(owner.firestore(),root+'materials/'+materialId))).data();
      assert.equal(material.scheduledDecisionId,decision.pointer.decisionId);
      assert.equal(digest(Buffer.from(await getBytes(ref(owner.storage('gs://'+target.bucket),material.storagePath)))),mediaHash);
      await assertFails(getDoc(doc(foreign.firestore(),root+'materials/'+materialId)));
      await assertFails(getBytes(ref(foreign.storage('gs://'+target.bucket),material.storagePath)));
      const reader=createMaterialTextReader({db,bucket});
      const auth={uid,token:{}};
      const read=async(kind,sha256)=>reader({auth,data:{kind,sha256,materialId}});
      assert.equal(digest((await read('learning',decision.pointer.learning)).text),decision.pointer.learning);
      assert.equal(digest((await read('subtitle',subtitleHash)).text),subtitleHash);
      await assert.rejects(()=>reader({auth:{uid:'foreign-owner',token:{}},data:{kind:'subtitle',sha256:subtitleHash,materialId}}));
      const vocabulary=await searchVocabulary(db,auth,{word:'today',scope:'private'});
      assert.deepEqual(vocabulary.matches.map(row=>row.content.materialId),[materialId]);
      assert.equal(vocabulary.readPositions,3);
      const selected=vocabulary.matches[0];
      const selection={content:selected.content,transcriptSha256:selected.transcriptSha256,segmentId:selected.postings[0].segmentId};
      const store=createContentStorage(bucket);
      const segment=await resolveVocabularySegment(db,auth,selection,store.read);
      assert.match(segment.english,/today/);
      let signatures=0;
      const playback=createMediaPlaybackHandler({
        verifyMaterial:(owner,id,sha)=>verifiedMediaPath(db,owner,id,sha),
        signRead:async path=>{
          signatures++;
          assert.equal(path,material.storagePath);
          return 'https://offline-signer.example.test/playback';
        }
      });
      await assert.rejects(playback({auth,data:{materialId,sha256:'0'.repeat(64)}}),{code:'failed-precondition'});
      assert.equal(signatures,0);
      assert.equal((await playback({auth,data:{materialId,sha256:mediaHash}})).url,'https://offline-signer.example.test/playback');
      const signRead=async audio=>{
        signatures++;
        const [bytes]=await bucket.file(audio.objectPath,{generation:audio.objectGeneration}).download();
        assert.equal(digest(bytes),mediaHash);
        return 'https://offline-signer.example.test/vocabulary?generation='+audio.objectGeneration;
      };
      const audio=await resolveVocabularyAudio(db,auth,selection,{loadArtifact:store.read,signRead});
      assert.equal(audio.audioSha256,mediaHash);
      if(coordinator){
        const oldFence=await coordinator.observe('fixture-pub','old-reader');
        const changing=await coordinator.observe('fixture-pub','revision-race');
        await coordinator.accept('fixture-pub',oldFence.observationId,'CATALOG_READER_FENCE_CONFLICT');
        coordinator.beforeCreditCAS(async()=>{
          const catalog=db.doc(c.state),before=(await catalog.get()).data().revision;
          await db.doc(root+'libraryChanges/folderName_unrelated').create({
            schemaVersion:1,ownerId:uid,field:'folderName',entityId:'unrelated',value:'Concurrent folder',revision:1,opId:randomUUID(),
          });
          const cutoff=Date.now()+10_000;
          let revision=before;
          do{await delay(100);revision=(await catalog.get()).data().revision;}while(revision===before&&Date.now()<cutoff);
          assert.equal(revision,before+1);
        });
        await coordinator.accept('fixture-pub',changing.observationId,'CATALOG_REVISION_CONFLICT');
        assert.deepEqual(coordinator.projection('fixture-pub'),[]);
        const stale=await coordinator.observe('fixture-pub','slow-reader');
        await delay(30_080);
        assert.equal((await coordinator.accept('fixture-pub',stale.observationId)).status,'STALE');
        assert.deepEqual(coordinator.projection('fixture-pub'),[]);
        const finalRead=await coordinator.observe('fixture-pub','fresh-reader');
        const before=coordinator.meter();
        coordinator.loseACK('scheduledCatalogAttempts');
        coordinator.interruptProjection();
        await coordinator.measured('catalog-acceptance',()=>coordinator.accept('fixture-pub',finalRead.observationId,'FIXTURE_PROJECTION_INTERRUPTED'));
        assert.deepEqual(coordinator.projection('fixture-pub'),[]);
        await coordinator.restart();
        const recovered=await coordinator.measured('restart-recovery',()=>coordinator.closeout('fixture-pub'));
        assert.equal(recovered.status,'CREDIT');
        assert.equal(recovered.decisionId,decision.pointer.decisionId);
        assert.deepEqual(await coordinator.measured('duplicate-credit-replay',
          ()=>coordinator.accept('fixture-pub',finalRead.observationId)),recovered);
        const [projection]=coordinator.projection('fixture-pub');
        assert.equal(projection.accepted_at,recovered.acceptedAt);
        assert.equal(projection.classification,'CREDIT');
        assert.equal(projection.receipt_digest,recovered.proofDigest);
        assert.equal(coordinator.projection('fixture-pub').length,1);
        const after=coordinator.meter();
        console.info(JSON.stringify({event:'p425_durable_credit',decisionId:recovered.decisionId,acceptedAt:recovered.acceptedAt,
          revision:recovered.revision,cost:Object.fromEntries(Object.keys(after).map(key=>[key,after[key]-before[key]]))}));
      }
      const repaired=await scheduledOptions.projectSharedContent({target:{...target,material_id:materialId},
        readback:result.readback,scheduledDecisionId:decision.pointer.decisionId});
      assert.equal(repaired.releaseId,head.data().releaseId);
      assert.equal(repaired.generation,head.data().generation);
      await removeCandidate(db,selection.content,{expectedGeneration:head.data().generation,
        generation:head.data().generation+1,authorize:async()=>true});
      await assert.rejects(resolveVocabularyAudio(db,auth,selection,{loadArtifact:store.read,signRead}),/CONTENT_NOT_CURRENT/);
      assert.equal(signatures,2);
      assert.deepEqual((await searchVocabulary(db,auth,{word:'today',scope:'private'})).matches,[]);
      if(!coordinator&&process.env.ELP_RUN_V3_DIRECT_INBOX!=='1'){
        // Retain the original Catalog version and cause a normal concurrent
        // Catalog update through the Firestore source trigger.
        const title=db.doc(root+'libraryChanges/materialTitle_'+materialId);
        const previous=(await title.get()).data();
        await title.update({value:'Concurrent fixture title',revision:previous.revision+1,opId:randomUUID()});
        const cutoff=Date.now()+10_000,stateRef=db.doc(c.state);
        let advanced;
        do{
          await delay(200);
          advanced=await stateRef.get();
        }while(advanced.data().revision===state.data().revision&&Date.now()<cutoff);
        assert.equal(advanced.data().revision,state.data().revision+1);
        // Demonstrate the same-database CAS boundary with an isolated receipt
        // fixture. This collection is never read by the Coordinator.
        const fixtureReceipt=db.doc(root+'catalogQualification/'+inbox.id);
        const recognition=db.batch();
        recognition.update(stateRef,{revision:state.data().revision},{lastUpdateTime:state.updateTime});
        recognition.create(fixtureReceipt,{publicationId:decision.pointer.publication,revision:state.data().revision});
        await assert.rejects(recognition.commit(),error=>error.code===9);
        assert.equal((await fixtureReceipt.get()).exists,false);
        assert.equal((await stateRef.get()).data().revision,advanced.data().revision);
        console.info(JSON.stringify({event:'p424_stale_catalog_revision_rejected',observedRevision:state.data().revision,
          currentRevision:advanced.data().revision,fixtureReceiptCreated:false}));
      }
    }
  }finally{
    if(coordinator)await coordinator.stop();
    await db.terminate();
    if(readerEnvironment)await readerEnvironment.cleanup();
    if(app)await require('firebase-admin/app').deleteApp(app);
    await rm(dir,{recursive:true,force:true});
  }
});

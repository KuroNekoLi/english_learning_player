const { createHash } = require('node:crypto');
const { initializeApp } = require('firebase-admin/app');
const { getAuth } = require('firebase-admin/auth');
const { getFirestore, FieldValue } = require('firebase-admin/firestore');
const { getStorage } = require('firebase-admin/storage');
const { onCall, onRequest, HttpsError } = require('firebase-functions/v2/https');
const { onDocumentWritten, onDocumentCreated } = require('firebase-functions/v2/firestore');
const { onSchedule } = require('firebase-functions/v2/scheduler');
const { runScheduledRetention } = require('./sync-retention-schedule.cjs');
const { defineBoolean, defineString } = require('firebase-functions/params');
const { isReadOnlyLogin, isGoogleOwner, readerEmail } = require('./access.cjs');
const { createMediaPlaybackHandler, verifiedMediaPath, verifiedPlatformMediaPath } = require('./media-playback.cjs');
const { createMaterialTextReader, createCloudStorageBrowser, createCloudStorageUrlReader, createCloudStorageTextReader } = require('./material-text-reader.cjs');
const { createJournalWriter } = require('./sync-delta.cjs');
const { createCatalogProjector } = require('./catalog-projector.cjs');
const { createProgressSnapshotProjector } = require('./progress-snapshot.cjs');
const { createExplorerLibraryAdmin } = require('./explorer-library-admin.cjs');
const { createExplorerFileAdmin } = require('./explorer-file-admin.cjs');
const { createExplorerStorageAdmin } = require('./explorer-storage-admin.cjs');
const {createV3CatalogProjector,sourceTarget}=require('./sync-v3-catalog.cjs');
const {createV3ProgressProjector}=require('./sync-v3-progress.cjs');
const {createV3WordBankProjector}=require('./sync-v3-word-bank.cjs');
const {createPublicationInboxWorker,dispatchCatalogSource}=require('./sync-v3-publication-inbox.cjs');
const {createSourceRecovery}=require('./sync-v3-source-recovery.cjs');
const {retainDomain}=require('./sync-v3-retention.cjs');
const {publishWordBankBaseline}=require('./sync-v3-word-bank-baseline.cjs');
const {collectWordBaselines}=require('./sync-v3-baseline-gc.cjs');
const {createWriterMaintenance}=require('./sync-writer-maintenance.cjs');
const { PLATFORM_OWNER } = require('./sync-v3-domain.cjs');
const { ensureUserSyncV3Bootstrap } = require('./sync-v3-user-bootstrap.cjs');
const {createCategoryChangeHandler}=require('./category-taxonomy.cjs');

initializeApp();

const deltaWriter = createJournalWriter({ db: getFirestore(), FieldValue });
const syncProtocolVersion=defineString('ELP_SYNC_PROTOCOL_VERSION',{default:'2'});
const writerFreeze=defineBoolean('ELP_SYNC_WRITES_FROZEN',{default:false});
const writerMaintenance=createWriterMaintenance({isFrozen:()=>writerFreeze.value(),HttpsError});
function usesV3(){
  const version=syncProtocolVersion.value();
  if(version!=='2'&&version!=='3')throw new Error('Unsupported ELP sync protocol.');
  return version==='3';
}
const v3Options={db:getFirestore(),FieldValue};
const v3Catalog=createV3CatalogProjector(v3Options);
const v3Progress=createV3ProgressProjector(v3Options);
const v3WordBank=createV3WordBankProjector(v3Options);
const v3Inbox=createPublicationInboxWorker({...v3Options,projectCatalog:v3Catalog});
const v3Recovery=createSourceRecovery({...v3Options,operations:{
  catalog:({uid,eventId,task,sourceRecoveryToken})=>v3Catalog({uid,eventId,targets:task.targets,sourceRecoveryToken}),
  progress:({uid,eventId,task,sourceRecoveryToken})=>v3Progress({id:eventId,params:{uid,materialId:task.id}},sourceRecoveryToken),
  wordBank:({uid,eventId,task,sourceRecoveryToken})=>v3WordBank({id:eventId,params:{uid,word:task.id,contextId:task.id}},task.scope,sourceRecoveryToken),
}});
const catalogProjector = createCatalogProjector({ db: getFirestore(), FieldValue });
const accountSnapshotEnabled = defineBoolean('ELP_ACCOUNT_SNAPSHOT_ENABLED', { default: false });
const progressSnapshotProjector = createProgressSnapshotProjector({ db: getFirestore(), FieldValue });
const progressSnapshotEnabled = defineBoolean('ELP_PROGRESS_SNAPSHOT_ENABLED', { default: true });
const deltaRegion = process.env.ELP_PROGRESS_REGION || 'us-central1';
// Keep a reversible cutover gate until every active client is on Snapshot V2.
// Word bank/context triggers also publish V2 and must not use this gate.
const legacyCatalogJournalEnabled = defineBoolean('ELP_LEGACY_CATALOG_JOURNAL_ENABLED', { default: true });
function legacyJournal(event, scope, id, materialId) {
  return !usesV3() && legacyCatalogJournalEnabled.value() ? deltaWriter(event, scope, id, materialId) : null;
}
const retentionMode = defineString('ELP_SYNC_RETENTION_MODE', { default: 'off' });
const wordBankRetentionMode = defineString('ELP_WORD_BANK_RETENTION_MODE', { default: 'off' });
const retentionOwner = defineString('ELP_SYNC_RETENTION_OWNER_UID', { default: '' });
exports.scheduledCatalogRetention = onSchedule({
  schedule: '0 4 * * *',
  timeZone: 'Asia/Taipei',
  region: deltaRegion,
  maxInstances: 1,
  retryCount: 0,
}, writerMaintenance.scheduled(async () => {
  if(!usesV3())return runScheduledRetention({
    db:getFirestore(),FieldValue,mode:retentionMode.value(),wordBankMode:wordBankRetentionMode.value(),uid:retentionOwner.value().trim()
  });
  const uid=retentionOwner.value().trim();
  if(!uid)throw new Error('V3 retention owner required.');
  const run=async(targetUid,domain)=>{
    const mode=domain==='wordBank'?wordBankRetentionMode.value():retentionMode.value();
    if(domain==='wordBank'&&mode==='apply')await publishWordBankBaseline({...v3Options,uid:targetUid});
    const result=await retainDomain({...v3Options,uid:targetUid,domain,mode});
    if(domain==='wordBank')await collectWordBaselines({...v3Options,uid:targetUid,mode});
    return result;
  };
  const targets=[
    [PLATFORM_OWNER,'catalog'],
    ...['catalog','progress','wordBank'].map(d=>[uid,d]),
  ];
  const results=await Promise.allSettled(targets.map(([targetUid,domain])=>run(targetUid,domain)));
  for(const r of results)if(r.status==='rejected')console.error('V3 retention failed.',{code:r.reason?.code??'unknown'});
  return results.map(r=>r.status);
}));
exports.projectV3PublicationInbox=onDocumentCreated({
  document:'users/{uid}/publicationProjectionInbox/{inboxId}',region:deltaRegion,retry:false,
},event=>usesV3()?v3Inbox.process(event.params.uid,event.params.inboxId):null);
exports.projectPlatformV3PublicationInbox=onDocumentCreated({
  document:'platformCatalog/v1/publicationProjectionInbox/{inboxId}',region:deltaRegion,retry:false,
},event=>usesV3()?v3Inbox.process(PLATFORM_OWNER,event.params.inboxId):null);
exports.recoverV3PublicationInbox=onSchedule({
  schedule:'every 5 minutes',region:deltaRegion,maxInstances:1,retryCount:0,
},async()=>{
  if(!usesV3())return null;
  const uid=retentionOwner.value().trim();
  const jobs=[
    v3Inbox.recoverDue(PLATFORM_OWNER),
    v3Recovery.recoverDue(PLATFORM_OWNER,'catalog'),
    ...(uid?[v3Inbox.recoverDue(uid),...['catalog','progress','wordBank'].map(domain=>v3Recovery.recoverDue(uid,domain))]:[]),
  ];
  const results=await Promise.allSettled(jobs);
  for(const r of results)if(r.status==='rejected')console.error('V3 recovery failed.',{code:r.reason?.code??'unknown'});
  return results.map(r=>r.status);
});

exports.bootstrapUserSyncV3=onCall({
  region:deltaRegion,timeoutSeconds:30,invoker:'public',
},writerMaintenance.callable(async request=>{
  const uid=request.auth?.uid;
  if(!id(uid))throw new HttpsError('unauthenticated','Sign in to initialize sync.');
  if(isReadOnlyLogin(request.auth.token))throw new HttpsError('permission-denied','Read-only account cannot initialize sync.');
  return ensureUserSyncV3Bootstrap({db:getFirestore(),FieldValue,uid});
}));

exports.syncCategoryChange=onCall({region:deltaRegion,timeoutSeconds:30,invoker:"public"},
  writerMaintenance.callable(createCategoryChangeHandler({db:getFirestore(),HttpsError})));

const catalogTriggerOptions = {
  region: deltaRegion,
  retry: true,
  maxInstances: 1,
  concurrency: 1,
};

function catalogMutation(event, scope, id) {
  const before = event.data?.before;
  const after = event.data?.after;
  if (!before || !after) throw new Error('Missing catalog source snapshots.');
  const source = after.exists ? after : before;
  return {
    scope,
    id,
    operation: after.exists ? 'upsert' : 'delete',
    entity: source.data(),
  };
}

async function projectCatalogWhenEnabled(event, scope, id, ownerOverride = null) {
  try {
    if(usesV3()){
      const uid = ownerOverride ?? event.params.uid;
      const {materialId,language,documentId}=event.params;
      if(scope==='subtitles'&&!['en','zh'].includes(language))return null;
      const relativePath={
        materials:'materials/'+id,subtitles:'materials/'+materialId+'/subtitleTracks/'+language,
        learning:'materials/'+materialId+'/learningDocuments/'+documentId,
        standaloneSubtitles:'standaloneSubtitleFiles/'+id,library:'libraryChanges/'+id,
      }[scope];
      return dispatchCatalogSource({db:getFirestore(),uid,event,relativePath,
        projectCatalog:({eventId,targets})=>v3Recovery.run(uid,'catalog',eventId,{targets})});
    }
    if (ownerOverride) return null;
    const enabled = accountSnapshotEnabled.value();
    if (!enabled) return null;
    const { uid, materialId, language, documentId } = event.params;
    if (scope === 'library') {
      const source = event.data?.after;
      const opId = source?.exists ? source.data()?.opId : null;
      if (opId) {
        const operationReceipt = await getFirestore().doc(`users/${uid}/syncV2/explorerOps/items/${opId}`).get();
        if (operationReceipt.exists) return null;
      }
    }
    const paths = {
      materials: `users/${uid}/materials/${id}`,
      subtitles: `users/${uid}/materials/${materialId}/subtitleTracks/${language}`,
      learning: `users/${uid}/materials/${materialId}/learningDocuments/${documentId}`,
      standaloneSubtitles: `users/${uid}/standaloneSubtitleFiles/${id}`,
      library: `users/${uid}/libraryChanges/${id}`,
    };
    const sourcePath = paths[scope];
    if (!sourcePath) throw new TypeError('Unsupported catalog source scope.');
    return await catalogProjector(
      event,
      catalogMutation(event, scope, id),
      getFirestore().doc(sourcePath),
    );
  } catch (error) {
    console.error('Catalog snapshot projection failed.', { scope, id, error });
    throw error;
  }
}

exports.journalMaterialChange = onDocumentWritten({
  document: 'users/{uid}/materials/{materialId}', region: deltaRegion, retry: true,
}, (event) => legacyJournal(event, 'materials', event.params.materialId, event.params.materialId));
exports.projectCatalogMaterialChange = onDocumentWritten({
  ...catalogTriggerOptions,
  document: 'users/{uid}/materials/{materialId}',
}, (event) => projectCatalogWhenEnabled(event, 'materials', event.params.materialId));
exports.journalSubtitleChange = onDocumentWritten({
  document: 'users/{uid}/materials/{materialId}/subtitleTracks/{language}', region: deltaRegion, retry: true,
}, (event) => legacyJournal(event, 'subtitles', `${event.params.materialId}:${event.params.language}`, event.params.materialId));
exports.projectCatalogSubtitleChange = onDocumentWritten({
  ...catalogTriggerOptions,
  document: 'users/{uid}/materials/{materialId}/subtitleTracks/{language}',
}, (event) => projectCatalogWhenEnabled(event, 'subtitles', `${event.params.materialId}:${event.params.language}`));
exports.journalLearningChange = onDocumentWritten({
  document: 'users/{uid}/materials/{materialId}/learningDocuments/{documentId}', region: deltaRegion, retry: true,
}, (event) => legacyJournal(event, 'learning', `${event.params.materialId}:${event.params.documentId}`, event.params.materialId));
exports.projectCatalogLearningChange = onDocumentWritten({
  ...catalogTriggerOptions,
  document: 'users/{uid}/materials/{materialId}/learningDocuments/{documentId}',
}, (event) => event.params.documentId === 'current'
  ? projectCatalogWhenEnabled(event, 'learning', `${event.params.materialId}:current`)
  : null);
exports.journalStandaloneSubtitleChange = onDocumentWritten({
  document: 'users/{uid}/standaloneSubtitleFiles/{fileId}', region: deltaRegion, retry: true,
}, (event) => legacyJournal(event, 'standaloneSubtitles', event.params.fileId));
exports.projectCatalogStandaloneSubtitleChange = onDocumentWritten({
  ...catalogTriggerOptions,
  document: 'users/{uid}/standaloneSubtitleFiles/{fileId}',
}, (event) => projectCatalogWhenEnabled(event, 'standaloneSubtitles', event.params.fileId));
exports.journalLibraryChange = onDocumentWritten({
  document: 'users/{uid}/libraryChanges/{changeId}', region: deltaRegion, retry: true,
}, (event) => legacyJournal(event, 'library', event.params.changeId));
exports.projectCatalogLibraryChange = onDocumentWritten({
  ...catalogTriggerOptions,
  document: 'users/{uid}/libraryChanges/{changeId}',
}, (event) => projectCatalogWhenEnabled(event, 'library', event.params.changeId));
exports.projectPlatformCatalogMaterialChange = onDocumentWritten({
  ...catalogTriggerOptions,
  document: 'platformCatalog/v1/materials/{materialId}',
}, (event) => projectCatalogWhenEnabled(event, 'materials', event.params.materialId, PLATFORM_OWNER));
exports.projectPlatformCatalogSubtitleChange = onDocumentWritten({
  ...catalogTriggerOptions,
  document: 'platformCatalog/v1/materials/{materialId}/subtitleTracks/{language}',
}, (event) => projectCatalogWhenEnabled(event, 'subtitles', `${event.params.materialId}:${event.params.language}`, PLATFORM_OWNER));
exports.projectPlatformCatalogLearningChange = onDocumentWritten({
  ...catalogTriggerOptions,
  document: 'platformCatalog/v1/materials/{materialId}/learningDocuments/{documentId}',
}, (event) => event.params.documentId === 'current'
  ? projectCatalogWhenEnabled(event, 'learning', `${event.params.materialId}:current`, PLATFORM_OWNER)
  : null);
exports.projectPlatformCatalogLibraryChange = onDocumentWritten({
  ...catalogTriggerOptions,
  document: 'platformCatalog/v1/libraryChanges/{changeId}',
}, (event) => projectCatalogWhenEnabled(event, 'library', event.params.changeId, PLATFORM_OWNER));
exports.journalProgressChange = onDocumentWritten({
  document: 'users/{uid}/progress/{materialId}', region: deltaRegion, retry: true,
}, (event) => legacyJournal(event, 'progress', event.params.materialId, event.params.materialId));
exports.projectProgressSparseSnapshot = onDocumentWritten({
  document: 'users/{uid}/progress/{materialId}', region: deltaRegion, retry: true,
}, (event) => usesV3()?v3Recovery.run(event.params.uid,'progress',event.id,{id:event.params.materialId}):progressSnapshotEnabled.value()?progressSnapshotProjector(event):null);
exports.journalWordBankChange = onDocumentWritten({
  document: 'users/{uid}/wordBank/{word}', region: deltaRegion, retry: true,
}, (event) => usesV3()?v3Recovery.run(event.params.uid,'wordBank',event.id,{scope:'wordBank',id:event.params.word}):deltaWriter(event,'wordBank',event.params.word));
exports.journalWordContextChange = onDocumentWritten({
  document: 'users/{uid}/wordContexts/{contextId}', region: deltaRegion, retry: true,
}, (event) => usesV3()?v3Recovery.run(event.params.uid,'wordBank',event.id,{scope:'wordContexts',id:event.params.contextId}):deltaWriter(event,'wordContexts',event.params.contextId));

const { createV3ReviewProjector } = require('./sync-v3-review.cjs');
const v3Review = createV3ReviewProjector({ db: getFirestore(), FieldValue });
exports.projectReviewCardChange = onDocumentWritten({
  document: 'users/{uid}/reviewCards/{cardId}', region: deltaRegion, retry: true,
}, (event) => v3Review({ uid: event.params.uid, eventId: event.id, scope: 'reviewCards', id: event.params.cardId }));
exports.projectReviewLogChange = onDocumentWritten({
  document: 'users/{uid}/reviewLogs/{logId}', region: deltaRegion, retry: true,
}, (event) => v3Review({ uid: event.params.uid, eventId: event.id, scope: 'reviewLogs', id: event.params.logId }));
exports.projectHabitDayChange = onDocumentWritten({
  document: 'users/{uid}/habitDays/{localDay}', region: deltaRegion, retry: true,
}, (event) => v3Review({ uid: event.params.uid, eventId: event.id, scope: 'habitDays', id: event.params.localDay }));

// Candidate only. Both server and client gates default off.
const contentVNextEnabled=defineBoolean('ELP_CONTENT_VNEXT_ENABLED',{default:false});
const {searchVocabulary}=require('./vocabulary-query.cjs');
const {resolveVocabularySegment,resolveVocabularyAudio}=require('./vocabulary-segment.cjs');
const {createContentStorage}=require('./content-storage.cjs');
function vocabularyCallable(action){
  return onCall({region:deltaRegion,timeoutSeconds:30,memory:'256MiB',invoker:'public'},async request=>{
    if(!contentVNextEnabled.value())throw new HttpsError('failed-precondition','Content search disabled.');
    if(!request.auth)throw new HttpsError('unauthenticated','Sign-in required.');
    try{return await action(request);}catch(error){
      const code=error?.message;
      if(code==='CONTENT_ACCESS_DENIED')throw new HttpsError('permission-denied','Content unavailable.');
      if(code==='CONTENT_QUERY_INVALID')throw new HttpsError('invalid-argument','Invalid content query.');
      if(code==='CONTENT_NOT_CURRENT')throw new HttpsError('failed-precondition','Content changed.');
      throw new HttpsError('unavailable','Content temporarily unavailable.');
    }
  });
}
exports.searchVocabularyVNext=vocabularyCallable(async request=>{
  const result=await searchVocabulary(getFirestore(),request.auth,request.data);
  return {matches:result.matches,nextCursor:result.nextCursor};
});
exports.readVocabularySegmentVNext=vocabularyCallable(request=>
  resolveVocabularySegment(getFirestore(),request.auth,request.data,createContentStorage(getStorage().bucket()).read));

exports.openVocabularyAudioVNext=vocabularyCallable(request=>{
  const store=createContentStorage(getStorage().bucket());
  return resolveVocabularyAudio(getFirestore(),request.auth,request.data,{loadArtifact:store.read,signRead:store.signRead});
});

exports.openMaterialPlayback = onCall({
  region: process.env.ELP_PROGRESS_REGION || 'us-central1',
  timeoutSeconds: 30,
  invoker: 'public',
}, createMediaPlaybackHandler({
  verifyMaterial: (owner, materialId, sha256) =>
    verifiedMediaPath(getFirestore(), owner, materialId, sha256),
  verifyPlatformMaterial: (materialId, sha256) =>
    verifiedPlatformMediaPath(getFirestore(), materialId, sha256),
  signRead: async (path, expires) => {
    const [url] = await getStorage().bucket().file(path).getSignedUrl({
      version: 'v4',
      action: 'read',
      expires,
    });
    return url;
  },
}));

exports.readSharedNewsroom = onCall({
  region: process.env.ELP_PROGRESS_REGION || 'us-central1',
  timeoutSeconds: 30,
  memory: '512MiB',
  invoker: 'public',
}, require('./shared-newsroom.cjs').createSharedNewsroom({
  db: getFirestore(), bucket: getStorage().bucket(),
}));

const publicAppCheckEnforced = defineBoolean('ELP_PUBLIC_APP_CHECK_ENFORCED', { default: false });

exports.readPublicShowcase = onCall({
  region: process.env.ELP_PROGRESS_REGION || 'us-central1',
  timeoutSeconds: 30,
  memory: '256MiB',
  invoker: 'public',
}, require('./shared-newsroom.cjs').createPublicShowcase({
  db: getFirestore(),
  bucket: getStorage().bucket(),
  isAppCheckEnforced: () => publicAppCheckEnforced.value(),
}));

exports.publicOgProxy = onRequest({
  region: deltaRegion,
  timeoutSeconds: 30,
  memory: '256MiB',
  invoker: 'public',
}, require('./public-og-proxy.cjs').createPublicOgProxy({
  db: getFirestore(),
  bucket: getStorage().bucket(),
}));

const { createDeleteUserAccountHandler } = require('./delete-user-account.cjs');
exports.deleteUserAccountData = onCall({
  region: deltaRegion,
  timeoutSeconds: 120,
  memory: '256MiB',
  invoker: 'public',
}, writerMaintenance.callable(createDeleteUserAccountHandler({
  db: getFirestore(),
  bucket: getStorage().bucket(),
  auth: getAuth(),
  HttpsError,
})));

exports.readMaterialText = onCall({
  region: process.env.ELP_PROGRESS_REGION || 'us-central1',
  timeoutSeconds: 30,
  memory: '512MiB',
  invoker: 'public',
}, createMaterialTextReader({ db: getFirestore(), bucket: getStorage().bucket() }));
exports.browseCloudStorage = onCall({
  region: process.env.ELP_PROGRESS_REGION || 'us-central1',
  timeoutSeconds: 30,
  invoker: 'public',
}, createCloudStorageBrowser({ bucket: getStorage().bucket() }));
exports.openCloudStorageObject = onCall({
  region: process.env.ELP_PROGRESS_REGION || 'us-central1',
  timeoutSeconds: 30,
  invoker: 'public',
}, createCloudStorageUrlReader({ bucket: getStorage().bucket() }));
exports.readCloudStorageText = onCall({
  region: process.env.ELP_PROGRESS_REGION || 'us-central1',
  timeoutSeconds: 30,
  memory: '512MiB',
  invoker: 'public',
}, createCloudStorageTextReader({ bucket: getStorage().bucket() }));

const id = (value) => typeof value === 'string' && /^[A-Za-z0-9_-]{1,128}$/.test(value);
const count = (value, min) => Number.isSafeInteger(value) && value >= min;
const hash = (value) => createHash('sha256').update(value).digest('hex');
const states = new Set(['playing', 'paused', 'stopped', 'completed']);
const readOnlyOwnerUid = defineString('ELP_READONLY_OWNER_UID', { default: '' });

exports.manageExplorerLibrary = onCall({
  region: process.env.ELP_PROGRESS_REGION || 'us-central1',
  timeoutSeconds: 30,
  invoker: 'public',
}, writerMaintenance.callable(createExplorerLibraryAdmin({
  db: getFirestore(),
  FieldValue,
  HttpsError,
  ownerUid: () => readOnlyOwnerUid.value().trim(),
  useV3: usesV3,
})));

exports.manageExplorerFile = onCall({region: process.env.ELP_PROGRESS_REGION || 'us-central1', timeoutSeconds: 300, memory: '512MiB', invoker: 'public'}, writerMaintenance.callable(createExplorerFileAdmin({db: getFirestore(), bucket: getStorage().bucket(), FieldValue, HttpsError, ownerUid: () => readOnlyOwnerUid.value().trim(), useV3: usesV3})));

exports.manageExplorerStorage = onCall({region: process.env.ELP_PROGRESS_REGION || 'us-central1', timeoutSeconds: 300, memory: '512MiB', invoker: 'public'}, writerMaintenance.callable(createExplorerStorageAdmin({db: getFirestore(), bucket: getStorage().bucket(), HttpsError, ownerUid: () => readOnlyOwnerUid.value().trim()})));

function parse(uid, data) {
  if (!id(uid) || !id(data?.opId) || !data?.payload ||
      typeof data.payload !== 'object' || Array.isArray(data.payload)) {
    throw new HttpsError('invalid-argument', 'Invalid progress operation.');
  }
  const value = data.payload;
  if (value.ownerId !== uid) {
    throw new HttpsError('permission-denied', 'The operation belongs to another account.');
  }
  if (value.schemaVersion !== 1 || !id(value.materialId) ||
      !id(value.deviceId) || !id(value.sessionId) ||
      !count(value.positionMs, 0) || !states.has(value.state) ||
      !count(value.sequence, 1) || !count(value.baseRevision, 0)) {
    throw new HttpsError('invalid-argument', 'Invalid checkpoint.');
  }
  const checkpoint = {
    schemaVersion: 1,
    ownerId: uid,
    materialId: value.materialId,
    deviceId: value.deviceId,
    sessionId: value.sessionId,
    positionMs: value.positionMs,
    state: value.state,
    sequence: value.sequence,
    baseRevision: value.baseRevision,
  };
  let resolution;
  if ('resolveCandidateId' in value) {
    if (!id(value.resolveCandidateId) ||
        !count(value.observedCanonicalRevision, 1) ||
        value.observedCanonicalRevision !== value.baseRevision ||
        typeof value.useCandidatePosition !== 'boolean') {
      throw new HttpsError('invalid-argument', 'Invalid conflict resolution.');
    }
    resolution = {
      resolveCandidateId: value.resolveCandidateId,
      observedCanonicalRevision: value.observedCanonicalRevision,
      useCandidatePosition: value.useCandidatePosition,
    };
  }
  const payload = { ...checkpoint, ...resolution };
  if (Object.keys(value).length !== Object.keys(payload).length ||
      hash(JSON.stringify(payload)) !== data.payloadHash) {
    throw new HttpsError('invalid-argument', 'Invalid payload hash.');
  }
  return { checkpoint, resolution };
}

exports.syncProgress = onCall({
  region: process.env.ELP_PROGRESS_REGION || 'us-central1',
  timeoutSeconds: 30,
  invoker: 'public',
}, writerMaintenance.callable(async (request) => {
  const uid = request.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in to sync progress.');
  if (isReadOnlyLogin(request.auth.token)) {
    throw new HttpsError('permission-denied', 'Password sign-in is read-only.');
  }
  const { checkpoint, resolution } = parse(uid, request.data);
  const { opId, payloadHash } = request.data;
  const db = getFirestore();
  const user = db.collection('users').doc(uid);
  const canonical = user.collection('progress').doc(checkpoint.materialId);
  const receipt = user.collection('progressReceipts').doc(opId);
  const streamId = hash(JSON.stringify([checkpoint.deviceId, checkpoint.sessionId]));
  const stream = canonical.collection('streams').doc(streamId);
  const candidateId = resolution?.resolveCandidateId ?? streamId;
  const candidate = canonical.collection('candidates').doc(candidateId);

  return db.runTransaction(async (tx) => {
    const previous = (await tx.get(receipt)).data();
    if (previous) {
      if (previous.payloadHash !== payloadHash) {
        throw new HttpsError('invalid-argument', 'Operation ID was already used.');
      }
      return previous.result;
    }
    const current = (await tx.get(canonical)).data();
    const highWater = (await tx.get(stream)).data()?.sequence ?? 0;
    const selected = resolution ? (await tx.get(candidate)).data() : null;
    const revision = current?.revision ?? 0;
    let result = {
      status: 'ignoredStale',
      canonicalRevision: revision,
      canonicalCheckpoint: current?.checkpoint ?? null,
    };

    if (checkpoint.sequence > highWater) {
      tx.set(stream, { sequence: checkpoint.sequence });
      if (resolution) {
        const choice = resolution.useCandidatePosition ? selected?.checkpoint : current?.checkpoint;
        if (selected && choice && revision === resolution.observedCanonicalRevision &&
            choice.positionMs === checkpoint.positionMs && choice.state === checkpoint.state) {
          tx.delete(candidate);
          result = acceptIfChanged();
        } else {
          result = { ...result, status: 'conflict', candidateId };
        }
      } else if (current?.checkpoint?.positionMs === checkpoint.positionMs &&
          current?.checkpoint?.state === checkpoint.state) {
        result = unchangedCanonical();
      } else if (checkpoint.baseRevision === revision) {
        result = accept();
      } else {
        tx.set(candidate, { checkpoint, createdAt: FieldValue.serverTimestamp() });
        result = { ...result, status: 'conflict', candidateId };
      }
    }
    tx.set(receipt, { payloadHash, result, createdAt: FieldValue.serverTimestamp() });
    return result;

    function accept() {
      const canonicalRevision = revision + 1;
      tx.set(canonical, { revision: canonicalRevision, checkpoint, updatedAt: FieldValue.serverTimestamp() });
      return { status: 'accepted', canonicalRevision, canonicalCheckpoint: checkpoint };
    }

    function acceptIfChanged() {
      return current?.checkpoint?.positionMs === checkpoint.positionMs &&
          current?.checkpoint?.state === checkpoint.state
        ? unchangedCanonical()
        : accept();
    }

    function unchangedCanonical() {
      // Progress is state synchronization: identical checkpoints advance the
      // stream receipt but must not rewrite canonical progress, journal, or
      // the sparse snapshot projection.
      return {
        status: 'accepted',
        canonicalRevision: revision,
        canonicalCheckpoint: current.checkpoint,
      };
    }
  });
}));

exports.provisionReadOnlyLogin = onCall({
  region: process.env.ELP_PROGRESS_REGION || 'us-central1',
  timeoutSeconds: 30,
  // The handler still verifies the Firebase Google owner and configured UID.
  invoker: 'public',
}, async (request) => {
  const ownerUid = request.auth?.uid;
  const allowedOwnerUid = readOnlyOwnerUid.value().trim();
  if (!isGoogleOwner(request.auth?.token, ownerUid, allowedOwnerUid)) {
    throw new HttpsError('permission-denied', 'This account cannot provision the reader.');
  }

  const username = request.data?.username;
  const password = request.data?.password;
  if (username !== 'kuroneko_li' || typeof password !== 'string' ||
      password.length < 6 || password.length > 4096) {
    throw new HttpsError('invalid-argument', 'Invalid reader credentials.');
  }

  const firebaseConfig = JSON.parse(process.env.FIREBASE_CONFIG || '{}');
  const projectId = process.env.GCLOUD_PROJECT || firebaseConfig.projectId || '';
  const email = readerEmail(username, projectId);
  const auth = getAuth();
  let reader;
  let created = false;
  try {
    try {
      reader = await auth.getUserByEmail(email);
      if (reader.customClaims?.elpReadOnlyOwnerUid !== ownerUid) {
        throw new HttpsError('already-exists', 'The reader identity is already assigned.');
      }
      await auth.updateUser(reader.uid, { password, disabled: false });
      reader = await auth.getUser(reader.uid);
    } catch (error) {
      if (error instanceof HttpsError) throw error;
      if (error.code !== 'auth/user-not-found') throw error;
      reader = await auth.createUser({ email, password, displayName: username });
      created = true;
    }
    await auth.setCustomUserClaims(reader.uid, {
      ...(reader.customClaims ?? {}),
      elpReadOnlyOwnerUid: ownerUid,
    });
    return { readerUid: reader.uid };
  } catch (error) {
    if (created && reader?.uid) {
      try {
        await auth.deleteUser(reader.uid);
      } catch (_) {
        // Keep the provisioning failure; no credential or token is logged.
      }
    }
    if (error instanceof HttpsError) throw error;
    if (error.code === 'auth/email-already-exists') {
      throw new HttpsError('already-exists', 'The reader identity is already assigned.');
    }
    throw new HttpsError('internal', 'Unable to provision the reader account.');
  }
});

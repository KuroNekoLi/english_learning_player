'use strict';

const { initializeApp } = require('firebase-admin/app');
const { getAuth } = require('firebase-admin/auth');
const { getFirestore, FieldValue } = require('firebase-admin/firestore');
const { getStorage } = require('firebase-admin/storage');
const { onCall, onRequest, HttpsError } = require('firebase-functions/v2/https');
const { onDocumentWritten, onDocumentCreated } = require('firebase-functions/v2/firestore');
const { onSchedule } = require('firebase-functions/v2/scheduler');
const { defineBoolean, defineString } = require('firebase-functions/params');

const { isReadOnlyLogin } = require('./src/auth/access.cjs');
const { createDeleteUserAccountHandler } = require('./src/auth/delete-user-account.cjs');
const { createProvisionReadOnlyLoginHandler } = require('./src/auth/provision-readonly-login.cjs');
const { createSyncProgressHandler } = require('./src/progress/sync-progress.cjs');
const { createWriterMaintenance } = require('./src/shared/writer-maintenance.cjs');
const { isValidId } = require('./src/shared/validators.cjs');
const { createV3CatalogProjector } = require('./src/sync_v3/catalog.cjs');
const { createV3ProgressProjector } = require('./src/sync_v3/progress.cjs');
const { createV3WordBankProjector } = require('./src/sync_v3/word-bank.cjs');
const { createV3ReviewProjector } = require('./src/sync_v3/review.cjs');
const { createPublicationInboxWorker, dispatchCatalogSource } = require('./src/sync_v3/publication-inbox.cjs');
const { createSourceRecovery } = require('./src/sync_v3/source-recovery.cjs');
const { retainDomain } = require('./src/sync_v3/retention.cjs');
const { publishWordBankBaseline } = require('./src/sync_v3/word-bank-baseline.cjs');
const { collectWordBaselines } = require('./src/sync_v3/baseline-gc.cjs');
const { PLATFORM_OWNER } = require('./src/sync_v3/domain.cjs');
const { ensureUserSyncV3Bootstrap } = require('./src/sync_v3/user-bootstrap.cjs');
const { createCategoryChangeHandler } = require('./src/explorer/category-taxonomy.cjs');
const { createExplorerLibraryAdmin } = require('./src/explorer/explorer-library-admin.cjs');
const { createExplorerFileAdmin } = require('./src/explorer/explorer-file-admin.cjs');
const { createExplorerStorageAdmin } = require('./src/explorer/explorer-storage-admin.cjs');
const { createMediaPlaybackHandler, verifiedMediaPath, verifiedPlatformMediaPath } = require('./src/media/media-playback.cjs');
const { createMaterialTextReader, createCloudStorageBrowser, createCloudStorageUrlReader, createCloudStorageTextReader } = require('./src/media/material-text-reader.cjs');
const { searchVocabulary } = require('./src/content/vocabulary-query.cjs');
const { resolveVocabularySegment, resolveVocabularyAudio } = require('./src/content/vocabulary-segment.cjs');
const { createContentStorage } = require('./src/content/content-storage.cjs');
const { createSharedNewsroom, createPublicShowcase } = require('./src/newsroom/shared-newsroom.cjs');
const { createPublicOgProxy } = require('./src/growth/public-og-proxy.cjs');

initializeApp();

const region = process.env.ELP_PROGRESS_REGION || 'us-central1';
const db = getFirestore();
const bucket = () => getStorage().bucket();
const v3Opts = { db, FieldValue };
const writerFreeze = defineBoolean('ELP_SYNC_WRITES_FROZEN', { default: false });
const maintenance = createWriterMaintenance({ isFrozen: () => writerFreeze.value(), HttpsError });
const retentionMode = defineString('ELP_SYNC_RETENTION_MODE', { default: 'off' });
const wordBankRetentionMode = defineString('ELP_WORD_BANK_RETENTION_MODE', { default: 'off' });
const retentionOwner = defineString('ELP_SYNC_RETENTION_OWNER_UID', { default: '' });
const readOnlyOwnerUid = defineString('ELP_READONLY_OWNER_UID', { default: '' });
const contentVNextEnabled = defineBoolean('ELP_CONTENT_VNEXT_ENABLED', { default: false });
const publicAppCheckEnforced = defineBoolean('ELP_PUBLIC_APP_CHECK_ENFORCED', { default: false });

const v3Catalog = createV3CatalogProjector(v3Opts);
const v3Progress = createV3ProgressProjector(v3Opts);
const v3WordBank = createV3WordBankProjector(v3Opts);
const v3Review = createV3ReviewProjector(v3Opts);
const v3Inbox = createPublicationInboxWorker({ ...v3Opts, projectCatalog: v3Catalog });
const v3Recovery = createSourceRecovery({
  ...v3Opts,
  operations: {
    catalog: ({ uid, eventId, task, sourceRecoveryToken }) => v3Catalog({ uid, eventId, targets: task.targets, sourceRecoveryToken }),
    progress: ({ uid, eventId, task, sourceRecoveryToken }) => v3Progress({ id: eventId, params: { uid, materialId: task.id } }, sourceRecoveryToken),
    wordBank: ({ uid, eventId, task, sourceRecoveryToken }) => v3WordBank({ id: eventId, params: { uid, word: task.id, contextId: task.id } }, task.scope, sourceRecoveryToken),
  },
});

const triggerOpts = { region, retry: true, maxInstances: 1, concurrency: 1 };
const callOpts = (extra = {}) => ({ region, timeoutSeconds: 30, invoker: 'public', ...extra });
const catalogTrigger = (document, relPath, platform = false) => onDocumentWritten({ ...triggerOpts, document }, (event) => {
  const uid = platform ? PLATFORM_OWNER : event.params.uid;
  if (event.params.language && !['en', 'zh'].includes(event.params.language)) return null;
  if (event.params.documentId && event.params.documentId !== 'current') return null;
  return dispatchCatalogSource({ db, uid, event, relativePath: relPath(event.params), projectCatalog: ({ eventId, targets }) => v3Recovery.run(uid, 'catalog', eventId, { targets }) });
});
const vocabCall = (action) => onCall(callOpts({ memory: '256MiB' }), async (request) => {
  if (!contentVNextEnabled.value()) throw new HttpsError('failed-precondition', 'Content search disabled.');
  if (!request.auth) throw new HttpsError('unauthenticated', 'Sign-in required.');
  try { return await action(request); } catch (err) {
    const map = { CONTENT_ACCESS_DENIED: ['permission-denied', 'Content unavailable.'], CONTENT_QUERY_INVALID: ['invalid-argument', 'Invalid content query.'], CONTENT_NOT_CURRENT: ['failed-precondition', 'Content changed.'] };
    const [code, msg] = map[err?.message] ?? ['unavailable', 'Content temporarily unavailable.'];
    throw new HttpsError(code, msg);
  }
});

exports.scheduledCatalogRetention = onSchedule({ schedule: '0 4 * * *', timeZone: 'Asia/Taipei', region, maxInstances: 1, retryCount: 0 }, maintenance.scheduled(async () => {
  const uid = retentionOwner.value().trim();
  if (!uid) throw new Error('V3 retention owner required.');
  const run = async (targetUid, domain) => {
    const mode = domain === 'wordBank' ? wordBankRetentionMode.value() : retentionMode.value();
    if (domain === 'wordBank' && mode === 'apply') await publishWordBankBaseline({ ...v3Opts, uid: targetUid });
    const result = await retainDomain({ ...v3Opts, uid: targetUid, domain, mode });
    if (domain === 'wordBank') await collectWordBaselines({ ...v3Opts, uid: targetUid, mode });
    return result;
  };
  const results = await Promise.allSettled([[PLATFORM_OWNER, 'catalog'], ...['catalog', 'progress', 'wordBank'].map((d) => [uid, d])].map(([t, d]) => run(t, d)));
  for (const r of results) if (r.status === 'rejected') console.error('V3 retention failed.', { code: r.reason?.code ?? 'unknown' });
  return results.map((r) => r.status);
}));
exports.projectV3PublicationInbox = onDocumentCreated({ document: 'users/{uid}/publicationProjectionInbox/{inboxId}', region, retry: false }, (e) => v3Inbox.process(e.params.uid, e.params.inboxId));
exports.projectPlatformV3PublicationInbox = onDocumentCreated({ document: 'platformCatalog/v1/publicationProjectionInbox/{inboxId}', region, retry: false }, (e) => v3Inbox.process(PLATFORM_OWNER, e.params.inboxId));
exports.recoverV3PublicationInbox = onSchedule({ schedule: 'every 5 minutes', region, maxInstances: 1, retryCount: 0 }, async () => {
  const uid = retentionOwner.value().trim();
  const jobs = [v3Inbox.recoverDue(PLATFORM_OWNER), v3Recovery.recoverDue(PLATFORM_OWNER, 'catalog'), ...(uid ? [v3Inbox.recoverDue(uid), ...['catalog', 'progress', 'wordBank'].map((d) => v3Recovery.recoverDue(uid, d))] : [])];
  const results = await Promise.allSettled(jobs);
  for (const r of results) if (r.status === 'rejected') console.error('V3 recovery failed.', { code: r.reason?.code ?? 'unknown' });
  return results.map((r) => r.status);
});
exports.bootstrapUserSyncV3 = onCall(callOpts(), maintenance.callable(async (req) => {
  const uid = req.auth?.uid;
  if (!isValidId(uid)) throw new HttpsError('unauthenticated', 'Sign in to initialize sync.');
  if (isReadOnlyLogin(req.auth.token)) throw new HttpsError('permission-denied', 'Read-only account cannot initialize sync.');
  return ensureUserSyncV3Bootstrap({ ...v3Opts, uid });
}));
exports.syncCategoryChange = onCall(callOpts(), maintenance.callable(createCategoryChangeHandler({ db, HttpsError })));
exports.projectCatalogMaterialChange = catalogTrigger('users/{uid}/materials/{materialId}', (p) => `materials/${p.materialId}`);
exports.projectCatalogSubtitleChange = catalogTrigger('users/{uid}/materials/{materialId}/subtitleTracks/{language}', (p) => `materials/${p.materialId}/subtitleTracks/${p.language}`);
exports.projectCatalogLearningChange = catalogTrigger('users/{uid}/materials/{materialId}/learningDocuments/{documentId}', (p) => `materials/${p.materialId}/learningDocuments/${p.documentId}`);
exports.projectCatalogStandaloneSubtitleChange = catalogTrigger('users/{uid}/standaloneSubtitleFiles/{fileId}', (p) => `standaloneSubtitleFiles/${p.fileId}`);
exports.projectCatalogLibraryChange = catalogTrigger('users/{uid}/libraryChanges/{changeId}', (p) => `libraryChanges/${p.changeId}`);
exports.projectPlatformCatalogMaterialChange = catalogTrigger('platformCatalog/v1/materials/{materialId}', (p) => `materials/${p.materialId}`, true);
exports.projectPlatformCatalogSubtitleChange = catalogTrigger('platformCatalog/v1/materials/{materialId}/subtitleTracks/{language}', (p) => `materials/${p.materialId}/subtitleTracks/${p.language}`, true);
exports.projectPlatformCatalogLearningChange = catalogTrigger('platformCatalog/v1/materials/{materialId}/learningDocuments/{documentId}', (p) => `materials/${p.materialId}/learningDocuments/${p.documentId}`, true);
exports.projectPlatformCatalogLibraryChange = catalogTrigger('platformCatalog/v1/libraryChanges/{changeId}', (p) => `libraryChanges/${p.changeId}`, true);
exports.projectProgressSparseSnapshot = onDocumentWritten({ document: 'users/{uid}/progress/{materialId}', region, retry: true }, (e) => v3Recovery.run(e.params.uid, 'progress', e.id, { id: e.params.materialId }));
exports.journalWordBankChange = onDocumentWritten({ document: 'users/{uid}/wordBank/{word}', region, retry: true }, (e) => v3Recovery.run(e.params.uid, 'wordBank', e.id, { scope: 'wordBank', id: e.params.word }));
exports.journalWordContextChange = onDocumentWritten({ document: 'users/{uid}/wordContexts/{contextId}', region, retry: true }, (e) => v3Recovery.run(e.params.uid, 'wordBank', e.id, { scope: 'wordContexts', id: e.params.contextId }));
exports.projectReviewCardChange = onDocumentWritten({ document: 'users/{uid}/reviewCards/{cardId}', region, retry: true }, (e) => v3Review({ uid: e.params.uid, eventId: e.id, scope: 'reviewCards', id: e.params.cardId }));
exports.projectReviewLogChange = onDocumentWritten({ document: 'users/{uid}/reviewLogs/{logId}', region, retry: true }, (e) => v3Review({ uid: e.params.uid, eventId: e.id, scope: 'reviewLogs', id: e.params.logId }));
exports.projectHabitDayChange = onDocumentWritten({ document: 'users/{uid}/habitDays/{localDay}', region, retry: true }, (e) => v3Review({ uid: e.params.uid, eventId: e.id, scope: 'habitDays', id: e.params.localDay }));
exports.searchVocabularyVNext = vocabCall(async (r) => { const res = await searchVocabulary(db, r.auth, r.data); return { matches: res.matches, nextCursor: res.nextCursor }; });
exports.readVocabularySegmentVNext = vocabCall((r) => resolveVocabularySegment(db, r.auth, r.data, createContentStorage(bucket()).read));
exports.openVocabularyAudioVNext = vocabCall((r) => { const s = createContentStorage(bucket()); return resolveVocabularyAudio(db, r.auth, r.data, { loadArtifact: s.read, signRead: s.signRead }); });
exports.openMaterialPlayback = onCall(callOpts(), createMediaPlaybackHandler({ verifyMaterial: (o, m, s) => verifiedMediaPath(db, o, m, s), verifyPlatformMaterial: (m, s) => verifiedPlatformMediaPath(db, m, s), signRead: async (path, expires) => (await bucket().file(path).getSignedUrl({ version: 'v4', action: 'read', expires }))[0] }));
exports.readSharedNewsroom = onCall(callOpts({ memory: '512MiB' }), createSharedNewsroom({ db, bucket: bucket() }));
exports.readPublicShowcase = onCall(callOpts({ memory: '256MiB' }), createPublicShowcase({ db, bucket: bucket(), isAppCheckEnforced: () => publicAppCheckEnforced.value() }));
exports.publicOgProxy = onRequest(callOpts({ memory: '256MiB' }), createPublicOgProxy({ db, bucket: bucket() }));
exports.deleteUserAccountData = onCall(callOpts({ timeoutSeconds: 120, memory: '256MiB' }), maintenance.callable(createDeleteUserAccountHandler({ db, bucket: bucket(), auth: getAuth(), HttpsError })));
exports.readMaterialText = onCall(callOpts({ memory: '512MiB' }), createMaterialTextReader({ db, bucket: bucket() }));
exports.browseCloudStorage = onCall(callOpts(), createCloudStorageBrowser({ bucket: bucket() }));
exports.openCloudStorageObject = onCall(callOpts(), createCloudStorageUrlReader({ bucket: bucket() }));
exports.readCloudStorageText = onCall(callOpts({ memory: '512MiB' }), createCloudStorageTextReader({ bucket: bucket() }));
exports.manageExplorerLibrary = onCall(callOpts(), maintenance.callable(createExplorerLibraryAdmin({ db, FieldValue, HttpsError, ownerUid: () => readOnlyOwnerUid.value().trim(), useV3: () => true })));
exports.manageExplorerFile = onCall(callOpts({ timeoutSeconds: 300, memory: '512MiB' }), maintenance.callable(createExplorerFileAdmin({ db, bucket: bucket(), FieldValue, HttpsError, ownerUid: () => readOnlyOwnerUid.value().trim(), useV3: () => true })));
exports.manageExplorerStorage = onCall(callOpts({ timeoutSeconds: 300, memory: '512MiB' }), maintenance.callable(createExplorerStorageAdmin({ db, bucket: bucket(), HttpsError, ownerUid: () => readOnlyOwnerUid.value().trim() })));
exports.syncProgress = onCall(callOpts(), maintenance.callable(createSyncProgressHandler({ db, FieldValue, HttpsError })));
exports.provisionReadOnlyLogin = onCall(callOpts(), createProvisionReadOnlyLoginHandler({ auth: getAuth(), HttpsError, allowedOwnerUid: () => readOnlyOwnerUid.value() }));

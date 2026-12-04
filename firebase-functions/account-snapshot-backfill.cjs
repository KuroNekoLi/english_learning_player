'use strict';

const {
  SNAPSHOT_SCHEMA_VERSION,
  assertSnapshotFitsFirestore,
  firestoreDocumentSizeBytes,
  MAX_FIRESTORE_DOCUMENT_BYTES,
} = require('./account-snapshot.cjs');
const { applyCatalogMutation } = require('./catalog-projector.cjs');
const { validateProgressSnapshot } = require('./progress-snapshot.cjs');

const OWNER_ID = /^[A-Za-z0-9_-]{1,128}$/;

function buildAccountCatalogSnapshot({
  uid,
  epoch,
  catalogRevision,
  materials,
  libraryChanges,
  subtitleTracks,
  learningDocuments,
  standaloneSubtitles,
}) {
  if (!OWNER_ID.test(uid) || !Number.isSafeInteger(epoch) || epoch < 1 ||
      !Number.isSafeInteger(catalogRevision) || catalogRevision < 0) {
    throw new TypeError('Invalid account snapshot backfill scope.');
  }
  let snapshot = {
    schemaVersion: SNAPSHOT_SCHEMA_VERSION,
    epoch,
    revision: 0,
    highWater: 0,
    folders: [],
    materials: [],
    standaloneSubtitles: [],
    tombstones: [],
  };
  let sequence = 0;
  const apply = (scope, id, entity) => {
    snapshot = applyCatalogMutation(snapshot, {
      scope,
      id,
      operation: 'upsert',
      entity,
    }, ++sequence);
  };

  for (const entity of [...materials].sort((a, b) => a.materialId.localeCompare(b.materialId))) {
    if (entity.ownerId !== uid || entity.status !== 'cloudReady') {
      throw new TypeError('Backfill found a material outside the account or not ready.');
    }
    apply('materials', entity.materialId, entity);
  }
  for (const entity of [...libraryChanges].sort((a, b) =>
    a.revision - b.revision || a.opId.localeCompare(b.opId))) {
    if (entity.ownerId !== uid) throw new TypeError('Backfill found a cross-account library change.');
    apply('library', entity.opId, entity);
  }
  for (const entity of [...subtitleTracks].sort((a, b) =>
    a.materialId.localeCompare(b.materialId) ||
    a.languageTag.localeCompare(b.languageTag) || a.revision - b.revision)) {
    if (entity.ownerId !== uid) throw new TypeError('Backfill found a cross-account subtitle manifest.');
    apply('subtitles', `${entity.materialId}:${entity.languageTag}`, entity);
  }
  for (const entity of [...learningDocuments].sort((a, b) =>
    a.materialId.localeCompare(b.materialId))) {
    if (entity.ownerId !== uid) throw new TypeError('Backfill found a cross-account learning manifest.');
    apply('learning', `${entity.materialId}:${entity.documentId}`, entity);
  }
  for (const entity of [...standaloneSubtitles].sort((a, b) => a.fileId.localeCompare(b.fileId))) {
    if (entity.ownerId !== uid) throw new TypeError('Backfill found a cross-account standalone manifest.');
    apply('standaloneSubtitles', entity.fileId, entity);
  }

  // Backfill mutations build the current projection, but are not historical
  // journal events. Preserve the committed Journal cursor instead of creating
  // synthetic sequence numbers without corresponding event documents.
  snapshot.revision = catalogRevision;
  snapshot.highWater = catalogRevision;
  const size = assertSnapshotFitsFirestore(['users', uid, 'snapshots', 'catalog'], snapshot);
  if (!size.safe) {
    const error = new RangeError('Account catalog Snapshot exceeds the safe Firestore document size.');
    error.code = 'snapshot_requires_alternate_storage';
    error.documentBytes = size.documentBytes;
    throw error;
  }
  return snapshot;
}

function buildSparseProgressSnapshot({ epoch, progressRevision, progress }) {
  const entries = [...progress].map((document) => {
    if (!document || !OWNER_ID.test(document.id) ||
        !Number.isSafeInteger(document.fields?.revision) || document.fields.revision < 1 ||
        !document.fields.checkpoint || document.fields.checkpoint.materialId !== document.id) {
      throw new TypeError('Backfill found an invalid canonical progress document.');
    }
    return {
      materialId: document.id,
      revision: document.fields.revision,
      checkpoint: document.fields.checkpoint,
    };
  }).sort((a, b) => a.materialId.localeCompare(b.materialId));
  return validateProgressSnapshot({
    schemaVersion: 1,
    epoch,
    revision: progressRevision,
    highWater: progressRevision,
    entries,
  });
}

function createAccountSnapshotBackfill({ db, FieldValue }) {
  return async function backfill(uid) {
    if (typeof uid !== 'string' || !OWNER_ID.test(uid)) {
      throw new TypeError('Invalid account snapshot backfill owner.');
    }
    const user = db.collection('users').doc(uid);
    const [stateDoc, materialDocs, libraryDocs, standaloneDocs, progressDocs,
      subtitleDocs, learningDocs] = await Promise.all([
      user.collection('syncV2').doc('state').get(),
      user.collection('materials').get(),
      user.collection('libraryChanges').get(),
      user.collection('standaloneSubtitleFiles').get(),
      user.collection('progress').get(),
      db.collectionGroup('subtitleTracks').where('ownerId', '==', uid).get(),
      db.collectionGroup('learningDocuments').where('ownerId', '==', uid).get(),
    ]);
    const state = stateDoc.exists ? stateDoc.data() : {};
    const epoch = Number.isSafeInteger(state.epoch) && state.epoch > 0 ? state.epoch : 1;
    const catalogRevision = Number.isSafeInteger(state.catalogRevision) && state.catalogRevision >= 0
      ? state.catalogRevision : 0;
    const progressRevision = Number.isSafeInteger(state.progressRevision) && state.progressRevision >= 0
      ? state.progressRevision : 0;
    const materials = materialDocs.docs.map((doc) => ({ ...doc.data(), materialId: doc.id }));
    const libraryChanges = libraryDocs.docs.map((doc) => ({ ...doc.data(), opId: doc.data().opId ?? doc.id }));
    const standaloneSubtitles = standaloneDocs.docs.map((doc) => ({ ...doc.data(), fileId: doc.id }));
    const progress = progressDocs.docs.map((doc) => ({ id: doc.id, fields: doc.data() }));
    const subtitleTracks = subtitleDocs.docs.map((doc) => {
      if (doc.ref.parent.parent.parent.parent.id !== uid) {
        throw new Error('Backfill found a subtitle manifest outside the owner path.');
      }
      return {
        ...doc.data(),
        materialId: doc.ref.parent.parent.id,
        languageTag: doc.data().languageTag ?? doc.id,
      };
    });
    // Only the current pointer belongs in the catalog manifest. Historical
    // content-addressed Learning documents remain available for explicit access.
    const learningDocuments = learningDocs.docs
      .filter((doc) => doc.id === 'current')
      .map((doc) => {
        if (doc.ref.parent.parent.parent.parent.id !== uid) {
          throw new Error('Backfill found a learning manifest outside the owner path.');
        }
        return { ...doc.data(), materialId: doc.ref.parent.parent.id };
      });

    const catalog = buildAccountCatalogSnapshot({
      uid,
      epoch,
      catalogRevision,
      materials,
      libraryChanges,
      subtitleTracks,
      learningDocuments,
      standaloneSubtitles,
    });
    const progressSnapshot = buildSparseProgressSnapshot({ epoch, progressRevision, progress });
    const catalogDocumentBytes = firestoreDocumentSizeBytes(
      ['users', uid, 'snapshots', 'catalog'],
      catalog,
    );
    const progressDocumentBytes = firestoreDocumentSizeBytes(
      ['users', uid, 'snapshots', 'progress'],
      progressSnapshot,
    );
    if (progressDocumentBytes > MAX_FIRESTORE_DOCUMENT_BYTES) {
      throw new RangeError('Sparse progress Snapshot exceeds the Firestore document limit.');
    }
    const snapshotRef = user.collection('snapshots').doc('catalog');
    const progressRef = user.collection('snapshots').doc('progress');
    const stateRef = user.collection('syncV2').doc('state');
    await db.runTransaction(async (tx) => {
      const currentStateDoc = await tx.get(stateRef);
      const currentState = currentStateDoc.exists ? currentStateDoc.data() : {};
      // A concurrent projector would invalidate this read/build window. The
      // writer pause required by the backfill procedure avoids that race.
      if ((currentState.epoch ?? epoch) !== epoch ||
          (currentState.catalogRevision ?? catalogRevision) !== catalogRevision ||
          (currentState.progressRevision ?? progressRevision) !== progressRevision) {
        throw new Error('Sync State changed during snapshot backfill; retry after quiescing writers.');
      }
      tx.set(snapshotRef, catalog);
      tx.set(progressRef, progressSnapshot);
      tx.set(stateRef, {
        ...currentState,
        epoch,
        catalogRevision,
        progressRevision,
        wordBankRevision: Number.isSafeInteger(currentState.wordBankRevision)
          ? currentState.wordBankRevision : 0,
        catalogReady: true,
        progressReady: true,
        updatedAt: FieldValue.serverTimestamp(),
      });
    });
    return {
      epoch,
      catalogRevision,
      progressRevision,
      materials: catalog.materials.length,
      folders: catalog.folders.length,
      subtitleManifests: catalog.materials.reduce((count, item) => count + item.subtitleTracks.length, 0),
      learningManifests: catalog.materials.filter((item) => item.learningManifest != null).length,
      standaloneSubtitleManifests: catalog.standaloneSubtitles.length,
      progressEntries: progressSnapshot.entries.length,
      catalogDocumentBytesEstimate: catalogDocumentBytes,
      progressDocumentBytesEstimate: progressDocumentBytes,
    };
  };
}

module.exports = {
  buildAccountCatalogSnapshot,
  buildSparseProgressSnapshot,
  createAccountSnapshotBackfill,
};

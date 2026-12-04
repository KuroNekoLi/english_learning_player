'use strict';

const assert = require('node:assert/strict');
const path = require('node:path');
const { test } = require('node:test');
const functionsDir = path.resolve(__dirname, '../../firebase-functions');
const { initializeApp } = require(require.resolve('firebase-admin/app', { paths: [functionsDir] }));
const { getFirestore, FieldValue } = require(require.resolve('firebase-admin/firestore', { paths: [functionsDir] }));
const { createAccountSnapshotBackfill } = require('../../firebase-functions/account-snapshot-backfill.cjs');

test('snapshot backfill publishes catalog, sparse progress, and state atomically and is repeatable', {
  skip: process.env.ELP_RUN_FIREBASE_TEST !== '1',
}, async () => {
  const app = initializeApp({ projectId: 'demo-english-learning-player' }, `snapshot-backfill-${Date.now()}`);
  try {
    const db = getFirestore(app);
    const uid = `backfill-${Date.now()}`;
    const user = db.collection('users').doc(uid);
    const materialId = 'lesson-1';
    await user.collection('materials').doc(materialId).set({
      schemaVersion: 1, ownerId: uid, materialId, title: 'Lesson',
      audioAssetId: 'asset-1', assetSha256: 'a'.repeat(64), byteLength: 128,
      mediaType: 'audio/mp4', storagePath: `users/${uid}/assets/asset-1/${'a'.repeat(64)}`,
      status: 'cloudReady',
    });
    await user.collection('libraryChanges').doc('change-1').set({
      ownerId: uid, schemaVersion: 1, field: 'folderName', entityId: 'folder-1',
      value: 'Folder', revision: 1, opId: 'change-1',
    });
    await user.collection('materials').doc(materialId)
      .collection('subtitleTracks').doc('en').set({
        schemaVersion: 1, ownerId: uid, materialId, languageTag: 'en',
        sha256: 'b'.repeat(64), byteLength: 16, revision: 1,
        offsetMs: 0, storagePath: `users/${uid}/subtitles/${materialId}/${'b'.repeat(64)}`,
      });
    await user.collection('materials').doc(materialId)
      .collection('learningDocuments').doc('current').set({
        schemaVersion: 1, ownerId: uid, materialId,
        documentId: 'c'.repeat(64), sha256: 'c'.repeat(64), byteLength: 32,
        storagePath: `users/${uid}/learning/${materialId}/current`,
      });
    await user.collection('materials').doc(materialId)
      .collection('learningDocuments').doc('d'.repeat(64)).set({
        schemaVersion: 1, ownerId: uid, materialId,
        documentId: 'd'.repeat(64), sha256: 'd'.repeat(64), byteLength: 32,
        storagePath: `users/${uid}/learning/${materialId}/d`.repeat(1),
      });
    await user.collection('standaloneSubtitleFiles').doc('file-1').set({
      schemaVersion: 1, ownerId: uid, fileId: 'file-1', bindingId: 'binding-1',
      relativePath: 'Folder/lesson.srt', sha256: 'e'.repeat(64), byteLength: 42,
      revision: 1, createdAtMs: 1, updatedAtMs: 1,
    });
    const checkpoint = {
      schemaVersion: 1, ownerId: uid, materialId, deviceId: 'device-1',
      sessionId: 'session-1', positionMs: 500, state: 'paused', sequence: 1,
      baseRevision: 0,
    };
    await user.collection('progress').doc(materialId).set({
      revision: 1, checkpoint, updatedAt: FieldValue.serverTimestamp(),
    });

    const backfill = createAccountSnapshotBackfill({ db, FieldValue });
    const result = await backfill(uid);
    assert.deepEqual({
      materials: result.materials,
      folders: result.folders,
      subtitleManifests: result.subtitleManifests,
      learningManifests: result.learningManifests,
      standaloneSubtitleManifests: result.standaloneSubtitleManifests,
      progressEntries: result.progressEntries,
    }, {
      materials: 1, folders: 1, subtitleManifests: 1,
      learningManifests: 1, standaloneSubtitleManifests: 1, progressEntries: 1,
    });
    const catalogRef = user.collection('snapshots').doc('catalog');
    const progressRef = user.collection('snapshots').doc('progress');
    const stateRef = user.collection('syncV2').doc('state');
    const [catalog, progress, state] = await Promise.all([catalogRef.get(), progressRef.get(), stateRef.get()]);
    assert.equal(catalog.data().highWater, state.data().catalogRevision);
    assert.equal(progress.data().highWater, state.data().progressRevision);
    assert.equal('body' in catalog.data().materials[0], false);
    assert.equal(catalog.data().materials[0].learningManifest.documentId, 'c'.repeat(64));
    assert.equal(progress.data().entries[0].checkpoint.positionMs, 500);

    const repeated = await backfill(uid);
    assert.equal(repeated.catalogRevision, result.catalogRevision);
    assert.equal((await catalogRef.get()).data().materials.length, 1);
  } finally {
    await app.delete();
  }
});

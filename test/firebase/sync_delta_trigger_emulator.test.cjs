'use strict';

const assert = require('node:assert/strict');
const test = require('node:test');
const { Firestore } = require('../../firebase-functions/node_modules/@google-cloud/firestore');

const projectId = 'demo-english-learning-player';
const firestorePort = Number(process.env.ELP_FIREBASE_FIRESTORE_EMULATOR_PORT || 8080);
const authPort = Number(process.env.ELP_FIREBASE_AUTH_EMULATOR_PORT || 9099);

test('Functions Emulator journals a direct Firestore publisher write', {
  timeout: 30000,
  skip: process.env.ELP_RUN_FIREBASE_TEST !== '1',
}, async () => {
  const db = new Firestore({ projectId, host: `127.0.0.1:${firestorePort}`, ssl: false });
  try {
    const authResponse = await fetch(
      `http://127.0.0.1:${authPort}/identitytoolkit.googleapis.com/v1/accounts:signUp?key=fake-api-key`,
      {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({
          email: `wp33_${Date.now()}@example.test`,
          password: 'emulator-only-password',
          returnSecureToken: true,
        }),
      },
    );
    assert.equal(authResponse.status, 200, 'Auth Emulator should create the test owner');
    const { localId: uid, idToken } = await authResponse.json();
    const materialId = 'published-by-external-writer';
    const source = db.doc(`users/${uid}/materials/${materialId}`);
    await source.set({ title: 'emulator-only', ownerId: uid, materialId });

    const events = db.collection(`users/${uid}/syncChanges/materials/events`);
    let snapshot;
    const deadline = Date.now() + 15000;
    do {
      snapshot = await events.get();
      if (!snapshot.empty) break;
      await new Promise((resolve) => setTimeout(resolve, 100));
    } while (Date.now() < deadline);

    assert.equal(snapshot.size, 1, 'trigger should append one journal event');
    const event = snapshot.docs[0].data();
    assert.equal(event.ownerId, uid);
    assert.equal(event.entityScope, 'materials');
    assert.equal(event.entityId, materialId);
    assert.equal(event.operation, 'create');
    assert.equal(event.sourcePath, source.path);
    assert.ok(event.createdAt);
    assert.equal('title' in event, false, 'journal must not copy source content');
    assert.equal('payload' in event, false);

    // Exercise the same scoped Firestore REST runQuery endpoint used by Flutter.
    const queryResponse = await fetch(
      `http://127.0.0.1:${firestorePort}/v1/projects/${projectId}/databases/(default)/documents/users/${uid}/syncChanges/materials:runQuery`,
      {
        method: 'POST',
        headers: {
          authorization: `Bearer ${idToken}`,
          'content-type': 'application/json',
        },
        body: JSON.stringify({
          structuredQuery: {
            from: [{ collectionId: 'events' }],
            orderBy: [
              { field: { fieldPath: 'createdAt' }, direction: 'ASCENDING' },
              { field: { fieldPath: '__name__' }, direction: 'ASCENDING' },
            ],
            limit: 100,
          },
        }),
      },
    );
    assert.equal(queryResponse.status, 200, 'scoped runQuery should pass Owner rules');
    const queryRows = await queryResponse.json();
    assert.ok(
      queryRows.some(
        (row) =>
          row.document?.fields?.eventId?.stringValue === event.eventId,
      ),
      'runQuery should return the journal event',
    );
  } finally {
    await db.terminate();
  }
});

test('Catalog projector trigger advances a ready account snapshot after a material write', {
  timeout: 30000,
  skip: process.env.ELP_RUN_FIREBASE_TEST !== '1' ||
    process.env.ELP_RUN_CATALOG_PROJECTOR_TEST !== '1',
}, async () => {
  const db = new Firestore({ projectId, host: `127.0.0.1:${firestorePort}`, ssl: false });
  try {
    const authResponse = await fetch(
      `http://127.0.0.1:${authPort}/identitytoolkit.googleapis.com/v1/accounts:signUp?key=fake-api-key`,
      {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({
          email: `catalog_${Date.now()}@example.test`,
          password: 'emulator-only-password',
          returnSecureToken: true,
        }),
      },
    );
    assert.equal(authResponse.status, 200, 'Auth Emulator should create the test owner');
    const { localId: uid } = await authResponse.json();
    const user = db.doc(`users/${uid}`);
    const snapshot = user.collection('snapshots').doc('catalog');
    const state = user.collection('syncV2').doc('state');
    await snapshot.set({
      schemaVersion: 1,
      epoch: 1,
      revision: 0,
      highWater: 0,
      folders: [],
      materials: [],
      standaloneSubtitles: [],
      tombstones: [],
    });
    await state.set({ epoch: 1, catalogRevision: 0, catalogReady: true });

    const materialId = 'icloud-incremental-material';
    await user.collection('materials').doc(materialId).set({
      materialId,
      ownerId: uid,
      title: 'iCloud source title',
      audioAssetId: 'asset-icloud-incremental',
      assetSha256: 'a'.repeat(64),
      byteLength: 2048,
      mediaType: 'audio/mp4',
      status: 'cloudReady',
    });

    const deadline = Date.now() + 15000;
    let projected;
    do {
      projected = (await snapshot.get()).data();
      if (projected?.highWater === 1) break;
      await new Promise((resolve) => setTimeout(resolve, 100));
    } while (Date.now() < deadline);

    assert.equal(projected.highWater, 1, 'material trigger should advance the catalog snapshot');
    assert.equal(projected.materials[0].id, materialId);
    assert.equal(projected.materials[0].displayName, 'iCloud source title');
    assert.equal((await state.get()).data().catalogRevision, 1);

    await user.collection('materials').doc(materialId).update({ title: 'Updated iCloud title' });
    const updateDeadline = Date.now() + 15000;
    do {
      projected = (await snapshot.get()).data();
      if (projected?.highWater === 2) break;
      await new Promise((resolve) => setTimeout(resolve, 100));
    } while (Date.now() < updateDeadline);
    assert.equal(projected.highWater, 2, 'second source change should create a second projection');
    assert.equal(projected.materials[0].displayName, 'Updated iCloud title');
  } finally {
    await db.terminate();
  }
});

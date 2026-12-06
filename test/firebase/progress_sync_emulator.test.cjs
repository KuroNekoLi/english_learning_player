'use strict';

const assert = require('node:assert/strict');
const { createHash } = require('node:crypto');
const test = require('node:test');
const { Firestore } = require('../../firebase-functions/node_modules/@google-cloud/firestore');

const projectId = 'demo-english-learning-player';
const firestorePort = Number(process.env.ELP_FIREBASE_FIRESTORE_EMULATOR_PORT || 8080);
const authPort = Number(process.env.ELP_FIREBASE_AUTH_EMULATOR_PORT || 9099);
const functionsPort = Number(process.env.ELP_FIREBASE_FUNCTIONS_EMULATOR_PORT || 5001);

function payloadHash(payload) {
  return createHash('sha256').update(JSON.stringify(payload)).digest('hex');
}

async function callSyncProgress(idToken, payload, opId) {
  const hash = payloadHash(payload);
  const response = await fetch(
    `http://127.0.0.1:${functionsPort}/${projectId}/us-central1/syncProgress`,
    {
      method: 'POST',
      headers: {
        authorization: `Bearer ${idToken}`,
        'content-type': 'application/json',
      },
      body: JSON.stringify({
        data: {
          opId,
          payloadHash: hash,
          payload,
        },
      }),
    },
  );
  const body = await response.json();
  assert.equal(response.status, 200, JSON.stringify(body));
  return body.result ?? body.data;
}

test('syncProgress accepts unpublished-material progress without rewriting unchanged canonical state', {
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
          email: `progress_${Date.now()}@example.test`,
          password: 'emulator-only-password',
          returnSecureToken: true,
        }),
      },
    );
    assert.equal(authResponse.status, 200, 'Auth Emulator should create a test owner');
    const { localId: uid, idToken } = await authResponse.json();
    const materialId = 'local-only-lesson';
    const user = db.doc(`users/${uid}`);
    const material = user.collection('materials').doc(materialId);
    const canonical = user.collection('progress').doc(materialId);
    assert.equal((await material.get()).exists, false);

    const checkpoint = {
      schemaVersion: 1,
      ownerId: uid,
      materialId,
      deviceId: 'mac',
      sessionId: 'session-one',
      positionMs: 42000,
      state: 'paused',
      sequence: 1,
      baseRevision: 0,
    };
    const accepted = await callSyncProgress(idToken, checkpoint, 'progress-op-one');
    assert.equal(accepted.status, 'accepted');
    assert.equal(accepted.canonicalRevision, 1);
    assert.equal((await material.get()).exists, false, 'progress must not create a catalog material');

    const firstCanonical = await canonical.get();
    const firstUpdateTime = firstCanonical.updateTime.toMillis();
    const unchanged = await callSyncProgress(
      idToken,
      { ...checkpoint, sequence: 2, baseRevision: 1 },
      'progress-op-two',
    );
    assert.equal(unchanged.status, 'accepted');
    assert.equal(unchanged.canonicalRevision, 1, 'same state must not advance revision');
    const after = await canonical.get();
    assert.equal(after.data().revision, 1);
    assert.equal(after.updateTime.toMillis(), firstUpdateTime, 'same state must not rewrite canonical progress');
  } finally {
    await db.terminate();
  }
});

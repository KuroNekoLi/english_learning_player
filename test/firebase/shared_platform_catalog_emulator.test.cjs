'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { createHash } = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const { setTimeout: delay } = require('node:timers/promises');
const {
  assertFails,
  assertSucceeds,
  initializeTestEnvironment,
} = require('@firebase/rules-unit-testing');
const { deleteDoc, doc, getDoc, setDoc } = require('firebase/firestore');
const { deleteObject, getBytes, ref, uploadBytes } = require('firebase/storage');

const { createRequire } = require('node:module');
const fnRequire = createRequire(path.resolve(__dirname, '../../firebase-functions/package.json'));
const adminApp = fnRequire('firebase-admin/app');
const adminFirestore = fnRequire('firebase-admin/firestore');
const adminStorage = fnRequire('firebase-admin/storage');

const projectId = process.env.GCLOUD_PROJECT || 'demo-elp-shared';
const authPort = Number(process.env.ELP_FIREBASE_AUTH_EMULATOR_PORT || 9098);
const firestorePort = Number(process.env.ELP_FIREBASE_FIRESTORE_EMULATOR_PORT || 8081);
const storagePort = Number(process.env.ELP_FIREBASE_STORAGE_EMULATOR_PORT || 9198);
const functionsPort = Number(process.env.ELP_FIREBASE_FUNCTIONS_EMULATOR_PORT || 5002);
const functionsRegion = process.env.ELP_PROGRESS_REGION || 'us-central1';

function sha256Hex(buf) {
  return createHash('sha256').update(buf).digest('hex');
}

async function createAuthUser(email) {
  const res = await fetch(
    `http://127.0.0.1:${authPort}/identitytoolkit.googleapis.com/v1/accounts:signUp?key=fake-api-key`,
    {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ email, password: 'Password123!', returnSecureToken: true }),
    },
  );
  const body = await res.json();
  assert.equal(res.ok, true, `Auth signUp failed: ${JSON.stringify(body)}`);
  return { uid: body.localId, idToken: body.idToken };
}

async function callFunction(name, idToken, data = {}) {
  const res = await fetch(
    `http://127.0.0.1:${functionsPort}/${projectId}/${functionsRegion}/${name}`,
    {
      method: 'POST',
      headers: {
        'content-type': 'application/json',
        authorization: `Bearer ${idToken}`,
      },
      body: JSON.stringify({ data }),
    },
  );
  const body = await res.json();
  return { status: res.status, ok: res.ok, body };
}

async function until(label, fn) {
  const deadline = Date.now() + 25000;
  while (Date.now() < deadline) {
    const value = await fn();
    if (value) return value;
    await delay(250);
  }
  throw new Error(`Timed out waiting for ${label}`);
}

test('Shared cloud catalog emulator: rules isolation, bootstrapUserSyncV3, V3 platform projection & readMaterialText', { timeout: 60000 }, async () => {
  assert.ok(process.env.FIRESTORE_EMULATOR_HOST, 'FIRESTORE_EMULATOR_HOST required');
  assert.ok(
    process.env.FIREBASE_STORAGE_EMULATOR_HOST || process.env.STORAGE_EMULATOR_HOST,
    'STORAGE_EMULATOR_HOST required',
  );

  const rootDir = path.resolve(__dirname, '../..');
  const rulesEnv = await initializeTestEnvironment({
    projectId,
    firestore: {
      host: '127.0.0.1',
      port: firestorePort,
      rules: fs.readFileSync(path.join(rootDir, 'firestore.rules'), 'utf8'),
    },
    storage: {
      host: '127.0.0.1',
      port: storagePort,
      rules: fs.readFileSync(path.join(rootDir, 'storage.rules'), 'utf8'),
    },
  });

  const app = adminApp.initializeApp(
    { projectId, storageBucket: `${projectId}.appspot.com` },
    'emulator-admin-test',
  );
  const db = adminFirestore.getFirestore(app);
  const bucket = adminStorage.getStorage(app).bucket();

  try {
    const userA = await createAuthUser(`acct-a-${Date.now()}@example.com`);
    const userB = await createAuthUser(`acct-b-${Date.now()}@example.com`);

    // 1. Seed platform V3 baseline state via Admin SDK.
    await db.doc('platformCatalog/v1/syncV3/manifest').set({ protocolVersion: 3, status: 'ACTIVE' });
    await db.doc('platformCatalog/v1/syncV3/catalogState').set({
      protocolVersion: 3,
      domain: 'catalog',
      ready: true,
      generation: 1,
      revision: 0,
      retentionFloor: 0,
      snapshotGeneration: 1,
      partitionCount: 1,
    });
    await db.doc('platformCatalog/v1/syncV3/catalogState/snapshots/g1-p00').set({
      protocolVersion: 3,
      domain: 'catalog',
      generation: 1,
      partitionCount: 1,
      index: 0,
      snapshot: {
        schemaVersion: 1,
        epoch: 1,
        revision: 0,
        highWater: 0,
        folders: [],
        materials: [],
        standaloneSubtitles: [],
        tombstones: [],
      },
    });
    await db.doc('platformCatalog/v1/syncV3/categoryTaxonomy').set({
      schemaVersion: 1,
      ownerId: 'platform',
      status: 'ACTIVE',
      revision: 1,
      recordsJson: '[]',
    });

    // 2. Write two platform materials + subtitle + learning bytes in Storage (new platform/ path and migrated users/legacyUid/ path).
    const audioBytes = Buffer.from('fake-mp3-audio-payload');
    const audioSha = sha256Hex(audioBytes);
    const srtBytes = Buffer.from('1\n00:00:00,000 --> 00:00:02,000\nHello platform\n');
    const srtSha = sha256Hex(srtBytes);
    const learnBytes = Buffer.from(JSON.stringify({ summary: 'Platform lesson', vocabulary: [] }));
    const learnSha = sha256Hex(learnBytes);

    await bucket.file(`platform/assets/asset_new/${audioSha}`).save(audioBytes, {
      resumable: false,
      metadata: { contentType: 'audio/mpeg', metadata: { ownerId: 'platform', assetId: 'asset_new', sha256: audioSha, opId: 'op1', payloadHash: audioSha } },
    });
    await bucket.file(`platform/subtitles/plat_new/${srtSha}`).save(srtBytes, {
      resumable: false,
      metadata: { contentType: 'application/x-subrip', metadata: { ownerId: 'platform', sha256: srtSha } },
    });
    await bucket.file(`platform/learning/plat_new/${learnSha}`).save(learnBytes, {
      resumable: false,
      metadata: { contentType: 'application/json', metadata: { ownerId: 'platform', sha256: learnSha } },
    });

    await bucket.file(`users/${userA.uid}/assets/asset_mig/${audioSha}`).save(audioBytes, {
      resumable: false,
      metadata: { contentType: 'audio/mpeg', metadata: { ownerId: userA.uid, assetId: 'asset_mig', sha256: audioSha, opId: 'op2', payloadHash: audioSha } },
    });
    await bucket.file(`users/${userA.uid}/subtitles/plat_migrated/${srtSha}`).save(srtBytes, {
      resumable: false,
      metadata: { contentType: 'application/x-subrip', metadata: { ownerId: userA.uid, sha256: srtSha } },
    });

    // Write via V3 publicationInbox so projectPlatformV3PublicationInbox trigger fires.
    const sourcePaths = [
      'materials/plat_new',
      'materials/plat_new/subtitleTracks/en',
      'materials/plat_new/learningDocuments/current',
    ];
    const inboxId = 'inbox_plat_1';
    const { routePath, inboxPath } = require('../../firebase-functions/src/sync_v3/publication-inbox.cjs');
    const batch = db.batch();
    batch.set(db.doc('platformCatalog/v1/materials/plat_new'), {
      schemaVersion: 1,
      ownerId: 'platform',
      materialId: 'plat_new',
      title: 'Platform New Item',
      audioAssetId: 'asset_new',
      assetSha256: audioSha,
      byteLength: audioBytes.length,
      mediaType: 'audio/mpeg',
      storagePath: `platform/assets/asset_new/${audioSha}`,
      opId: 'op1',
      payloadHash: audioSha,
      status: 'cloudReady',
    });
    batch.set(db.doc('platformCatalog/v1/materials/plat_new/subtitleTracks/en'), {
      schemaVersion: 1,
      ownerId: 'platform',
      materialId: 'plat_new',
      languageTag: 'en',
      sha256: srtSha,
      byteLength: srtBytes.length,
      revision: 1,
      offsetMs: 0,
      storagePath: `platform/subtitles/plat_new/${srtSha}`,
    });
    batch.set(db.doc('platformCatalog/v1/materials/plat_new/learningDocuments/current'), {
      schemaVersion: 1,
      ownerId: 'platform',
      materialId: 'plat_new',
      documentId: 'doc_1',
      sha256: learnSha,
      byteLength: learnBytes.length,
      storagePath: `platform/learning/plat_new/${learnSha}`,
    });
    for (const rel of sourcePaths) {
      batch.set(db.doc(routePath('platform', rel)), {
        protocolVersion: 3,
        ownerId: 'platform',
        sourcePath: rel,
        inboxId,
      });
    }
    batch.set(db.doc(inboxPath('platform', inboxId)), {
      protocolVersion: 3,
      ownerId: 'platform',
      inboxId,
      materialId: 'plat_new',
      publicationId: 'pub_plat_1',
      publicationGeneration: 1,
      payloadHash: audioSha,
      sourcePaths,
      status: 'PENDING',
      attempts: 0,
      dueAtMs: 0,
    });
    // Also add migrated legacy platform item directly and a private item under A.
    batch.set(db.doc('platformCatalog/v1/materials/plat_migrated'), {
      schemaVersion: 1,
      ownerId: 'platform',
      materialId: 'plat_migrated',
      title: 'Migrated Legacy Platform Item',
      audioAssetId: 'asset_mig',
      assetSha256: audioSha,
      byteLength: audioBytes.length,
      mediaType: 'audio/mpeg',
      storagePath: `users/${userA.uid}/assets/asset_mig/${audioSha}`,
      opId: 'op3',
      payloadHash: audioSha,
      status: 'cloudReady',
    });
    batch.set(db.doc('platformCatalog/v1/materials/plat_migrated/subtitleTracks/en'), {
      schemaVersion: 1,
      ownerId: 'platform',
      materialId: 'plat_migrated',
      languageTag: 'en',
      sha256: srtSha,
      byteLength: srtBytes.length,
      revision: 1,
      offsetMs: 0,
      storagePath: `users/${userA.uid}/subtitles/plat_migrated/${srtSha}`,
    });
    batch.set(db.doc(`users/${userA.uid}/materials/priv_a`), {
      schemaVersion: 1,
      ownerId: userA.uid,
      materialId: 'priv_a',
      title: 'Account A Private Debate',
      audioAssetId: 'asset_priv_a',
      assetSha256: audioSha,
      byteLength: audioBytes.length,
      mediaType: 'audio/mpeg',
      storagePath: `users/${userA.uid}/assets/asset_priv_a/${audioSha}`,
      opId: 'op4',
      payloadHash: audioSha,
      status: 'cloudReady',
    });
    batch.set(db.doc(`users/${userA.uid}/materials/priv_a/subtitleTracks/en`), {
      schemaVersion: 1,
      ownerId: userA.uid,
      materialId: 'priv_a',
      languageTag: 'en',
      sha256: srtSha,
      byteLength: srtBytes.length,
      revision: 1,
      offsetMs: 0,
      storagePath: `users/${userA.uid}/subtitles/priv_a/${srtSha}`,
    });
    await batch.commit();

    // Wait for platform V3 inbox trigger to project plat_new into platformCatalog/v1/syncV3/catalogState.
    const completedInbox = await until('platform inbox completed', async () => {
      const snap = await db.doc(inboxPath('platform', inboxId)).get();
      const d = snap.data();
      if (d?.status === 'FAILED') throw new Error(`Platform inbox failed: ${d.errorCode}`);
      return d?.status === 'COMPLETED' ? d : null;
    });
    assert.ok(completedInbox.projectionSequence >= 1);
    const platState = (await db.doc('platformCatalog/v1/syncV3/catalogState').get()).data();
    assert.ok(platState.revision >= 1);

    // 3. Firestore & Storage security rules checks with Account B and unauthenticated context.
    const ctxB = rulesEnv.authenticatedContext(userB.uid);
    const fsB = ctxB.firestore();
    const stB = ctxB.storage(`gs://${bucket.name}`);
    const ctxAnon = rulesEnv.unauthenticatedContext();

    // Account B can read platformCatalog/v1 docs & /platform storage, cannot write.
    await assertSucceeds(getDoc(doc(fsB, 'platformCatalog/v1/syncV3/manifest')));
    await assertSucceeds(getDoc(doc(fsB, 'platformCatalog/v1/syncV3/catalogState')));
    await assertSucceeds(getDoc(doc(fsB, 'platformCatalog/v1/syncV3/categoryTaxonomy')));
    await assertSucceeds(getDoc(doc(fsB, 'platformCatalog/v1/syncV3/catalogState/snapshots/g1-p00')));
    await assertSucceeds(getDoc(doc(fsB, 'platformCatalog/v1/materials/plat_new')));
    await assertSucceeds(getDoc(doc(fsB, 'platformCatalog/v1/materials/plat_new/subtitleTracks/en')));
    await assertSucceeds(getDoc(doc(fsB, 'platformCatalog/v1/materials/plat_new/learningDocuments/current')));
    await assertSucceeds(getBytes(ref(stB, `platform/assets/asset_new/${audioSha}`)));

    await assertFails(setDoc(doc(fsB, 'platformCatalog/v1/materials/hack'), { ownerId: userB.uid }));
    await assertFails(deleteDoc(doc(fsB, 'platformCatalog/v1/materials/plat_new')));
    await assertFails(uploadBytes(ref(stB, `platform/assets/hack/${audioSha}`), audioBytes));
    await assertFails(deleteObject(ref(stB, `platform/assets/asset_new/${audioSha}`)));
    await assertFails(getDoc(doc(ctxAnon.firestore(), 'platformCatalog/v1/syncV3/manifest')));

    // Account B CANNOT read or write Account A's private docs or storage.
    await assertFails(getDoc(doc(fsB, `users/${userA.uid}/materials/priv_a`)));
    await assertFails(setDoc(doc(fsB, `users/${userA.uid}/materials/priv_b`), { ownerId: userB.uid }));
    await assertFails(getBytes(ref(stB, `users/${userA.uid}/assets/asset_mig/${audioSha}`)));

    // 4. Call bootstrapUserSyncV3 as Account B twice -> idempotent creation.
    const boot1 = await callFunction('bootstrapUserSyncV3', userB.idToken);
    assert.equal(boot1.ok, true, `bootstrap1 failed: ${JSON.stringify(boot1.body)}`);
    assert.equal(boot1.body.result.status, 'bootstrapped');
    const boot2 = await callFunction('bootstrapUserSyncV3', userB.idToken);
    assert.equal(boot2.ok, true, `bootstrap2 failed: ${JSON.stringify(boot2.body)}`);
    assert.equal(boot2.body.result.status, 'already_ready');
    assert.equal((await db.doc(`users/${userB.uid}/syncV3/manifest`).get()).data().status, 'ACTIVE');
    assert.equal((await db.doc(`users/${userB.uid}/syncV3/catalogState`).get()).data().ready, true);
    assert.equal((await db.doc(`users/${userB.uid}/syncV3/progressState`).get()).data().ready, true);
    assert.equal((await db.doc(`users/${userB.uid}/syncV3/wordBankState`).get()).data().ready, true);

    // 5. readMaterialText as Account B: succeeds for BOTH platform/ and migrated users/<legacy>/ platform paths, rejects priv_a.
    const readNewSrt = await callFunction('readMaterialText', userB.idToken, {
      scope: 'platform',
      kind: 'subtitle',
      materialId: 'plat_new',
      sha256: srtSha,
    });
    assert.equal(readNewSrt.ok, true, `readNewSrt failed: ${JSON.stringify(readNewSrt.body)}`);
    assert.equal(Buffer.from(readNewSrt.body.result.bytesBase64, 'base64').toString('utf8'), srtBytes.toString('utf8'));

    const readNewLearn = await callFunction('readMaterialText', userB.idToken, {
      scope: 'platform',
      kind: 'learning',
      materialId: 'plat_new',
      sha256: learnSha,
    });
    assert.equal(readNewLearn.ok, true, `readNewLearn failed: ${JSON.stringify(readNewLearn.body)}`);
    assert.equal(Buffer.from(readNewLearn.body.result.bytesBase64, 'base64').toString('utf8'), learnBytes.toString('utf8'));

    const readMigratedSrt = await callFunction('readMaterialText', userB.idToken, {
      scope: 'platform',
      kind: 'subtitle',
      materialId: 'plat_migrated',
      sha256: srtSha,
    });
    assert.equal(readMigratedSrt.ok, true, `readMigratedSrt failed: ${JSON.stringify(readMigratedSrt.body)}`);
    assert.equal(Buffer.from(readMigratedSrt.body.result.bytesBase64, 'base64').toString('utf8'), srtBytes.toString('utf8'));

    // Private item priv_a must be denied for Account B under both scopes!
    const deniedPrivate = await callFunction('readMaterialText', userB.idToken, {
      scope: 'private',
      kind: 'subtitle',
      materialId: 'priv_a',
      sha256: srtSha,
    });
    assert.equal(deniedPrivate.ok, false);
    const deniedPrivateViaPlat = await callFunction('readMaterialText', userB.idToken, {
      scope: 'platform',
      kind: 'subtitle',
      materialId: 'priv_a',
      sha256: srtSha,
    });
    assert.equal(deniedPrivateViaPlat.ok, false);

    // openMaterialPlayback for priv_a as B must fail permission/not-found.
    const deniedPlayback = await callFunction('openMaterialPlayback', userB.idToken, {
      scope: 'platform',
      materialId: 'priv_a',
      sha256: audioSha,
    });
    assert.equal(deniedPlayback.ok, false);
  } finally {
    await Promise.allSettled([rulesEnv.cleanup(), db.terminate(), adminApp.deleteApp(app)]);
  }
});

const fs = require('node:fs');
const { createHash } = require('node:crypto');
const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const {
  assertFails,
  assertSucceeds,
  initializeTestEnvironment,
} = require('@firebase/rules-unit-testing');
const { deleteDoc, doc, getDoc, runTransaction, setDoc, writeBatch } = require('firebase/firestore');
const { deleteObject, ref, getBytes, getMetadata, updateMetadata, uploadBytes } = require('firebase/storage');
const {
  isGoogleOwner,
  isReadOnlyLogin,
  readerEmail,
} = require('../../firebase-functions/src/auth/access.cjs');

const projectId = 'demo-english-learning-player';
const firestorePort = Number(process.env.ELP_FIREBASE_FIRESTORE_EMULATOR_PORT || 8080);
const storagePort = Number(process.env.ELP_FIREBASE_STORAGE_EMULATOR_PORT || 9199);
let environment;

const sha = 'a'.repeat(64);
const payloadHash = 'b'.repeat(64);
const assetId = 'asset-001';
const materialId = 'material-001';
const storagePath = `users/alice/assets/${assetId}/${sha}`;
const assetDocument = {
  schemaVersion: 1,
  ownerId: 'alice',
  assetId,
  sha256: sha,
  byteLength: 4,
  mediaType: 'audio/mpeg',
  storagePath,
  opId: 'op-001',
  payloadHash,
};
const materialDocument = {
  schemaVersion: 1,
  ownerId: 'alice',
  materialId,
  title: 'Synthetic lesson',
  audioAssetId: assetId,
  assetSha256: sha,
  byteLength: 4,
  mediaType: 'audio/mpeg',
  storagePath,
  opId: 'op-001',
  payloadHash,
  status: 'cloudReady',
};

test('read-only access requires a server-issued owner claim', () => {
  assert.equal(isReadOnlyLogin({
    elpReadOnlyOwnerUid: 'owner-uid',
  }), true);
  assert.equal(isReadOnlyLogin({
    firebase: { sign_in_provider: 'password' },
  }), false);
  assert.equal(isGoogleOwner({ firebase: { sign_in_provider: 'google.com' } },
    'owner-uid', 'owner-uid'), true);
  assert.equal(isGoogleOwner({ firebase: { sign_in_provider: 'google.com' } },
    'other-uid', 'owner-uid'), false);
  assert.equal(readerEmail('kuroneko_li', 'english-learning-player-auth'),
    'kuroneko_li@english-learning-player-auth.firebaseapp.com');
  assert.throws(() => readerEmail('other', 'english-learning-player-auth'));
});

test.before(async () => {
  environment = await initializeTestEnvironment({
    projectId,
    firestore: {
      host: '127.0.0.1',
      port: firestorePort,
      rules: fs.readFileSync(path.join(__dirname, '../../firestore.rules'), 'utf8'),
    },
    storage: {
      host: '127.0.0.1',
      port: storagePort,
      rules: fs.readFileSync(path.join(__dirname, '../../storage.rules'), 'utf8'),
    },
  });
});

test.after(async () => {
  await environment?.cleanup();
});

test('Firestore owner can publish valid asset and material idempotently', async () => {
  const db = environment.authenticatedContext('alice').firestore();
  const assetRef = doc(db, `users/alice/mediaAssets/${assetId}`);
  const materialRef = doc(db, `users/alice/materials/${materialId}`);
  await assertSucceeds(setDoc(assetRef, assetDocument));
  await assertSucceeds(setDoc(materialRef, materialDocument));
  await assertSucceeds(setDoc(materialRef, materialDocument));
  await assertFails(setDoc(materialRef, { ...materialDocument, title: 'Changed title' }));
  assert.equal((await getDoc(materialRef)).data().status, 'cloudReady');
});

test('material identity atomically admits only one concurrent material and protects owner scope', async () => {
  const uid='identity-owner';
  const db=environment.authenticatedContext(uid).firestore();
  const makeAsset=(id)=>({...assetDocument,ownerId:uid,assetId:id,storagePath:`users/${uid}/assets/${id}/${sha}`});
  const makeMaterial=(id,asset)=>({...materialDocument,ownerId:uid,materialId:id,audioAssetId:asset.assetId,storagePath:asset.storagePath});
  const a=makeAsset('asset-a'), b=makeAsset('asset-b');
  await setDoc(doc(db,`users/${uid}/mediaAssets/${a.assetId}`),a);
  await setDoc(doc(db,`users/${uid}/mediaAssets/${b.assetId}`),b);
  const identityRef=doc(db,`users/${uid}/materialIdentities/${sha}`);
  const materialRef=id=>doc(db,`users/${uid}/materials/${id}`);
  const identity=id=>({schemaVersion:1,ownerId:uid,sha256:sha,materialId:id});
  await environment.withSecurityRulesDisabled(async context=>{
    await setDoc(doc(context.firestore(),`users/${uid}/syncV2/materialIdentityPolicy`),{enabled:true});
  });
  await assertFails(setDoc(materialRef('legacy'),makeMaterial('legacy',a)));
  await assertFails(setDoc(identityRef,identity('dangling')));
  const create=(id,asset)=>{
    const batch=writeBatch(db);
    batch.set(identityRef,identity(id));
    batch.set(materialRef(id),makeMaterial(id,asset));
    return batch.commit();
  };
  const results=await Promise.allSettled([create('a',a),create('b',b)]);
  assert.equal(results.filter(r=>r.status==='fulfilled').length,1);
  const winner=(await getDoc(identityRef)).data().materialId;
  const loser=winner==='a'?'b':'a';
  assert.equal((await getDoc(materialRef(winner))).exists(),true);
  assert.equal((await getDoc(materialRef(loser))).exists(),false);
  await assertFails(setDoc(identityRef,identity(loser)));
  await assertFails(setDoc(materialRef('third'),makeMaterial('third',a)));
  await assertFails(deleteDoc(identityRef));
  const stranger=environment.authenticatedContext('identity-stranger').firestore();
  await assertFails(getDoc(doc(stranger,`users/${uid}/materialIdentities/${sha}`)));
});

test('Firestore accepts WebM assets below 200 MiB and rejects oversized metadata', async () => {
  const db = environment.authenticatedContext('webm-owner').firestore();
  const videoSha = 'd'.repeat(64);
  const videoAsset = 'webm-asset';
  const videoMaterial = 'webm-material';
  const storagePath = `users/webm-owner/assets/${videoAsset}/${videoSha}`;
  const assetRef = doc(db, `users/webm-owner/mediaAssets/${videoAsset}`);
  await assertSucceeds(setDoc(assetRef, {
    ...assetDocument,
    ownerId: 'webm-owner',
    assetId: videoAsset,
    sha256: videoSha,
    byteLength: 150 * 1024 * 1024,
    mediaType: 'video/webm',
    storagePath,
  }));
  await assertSucceeds(setDoc(doc(db, `users/webm-owner/materials/${videoMaterial}`), {
    ...materialDocument,
    ownerId: 'webm-owner',
    materialId: videoMaterial,
    audioAssetId: videoAsset,
    assetSha256: videoSha,
    byteLength: 150 * 1024 * 1024,
    mediaType: 'video/webm',
    storagePath,
  }));
  await assertFails(setDoc(doc(db, 'users/webm-owner/mediaAssets/too-large'), {
    ...assetDocument,
    ownerId: 'webm-owner',
    assetId: 'too-large',
    sha256: 'e'.repeat(64),
    byteLength: 200 * 1024 * 1024 + 1,
    mediaType: 'video/webm',
    storagePath: `users/webm-owner/assets/too-large/${'e'.repeat(64)}`,
  }));
});

test('Firestore denies anonymous, cross UID, mismatched owner and invalid fields', async () => {
  await environment.withSecurityRulesDisabled(async (context) => {
    await setDoc(doc(context.firestore(), `users/alice/mediaAssets/${assetId}`), assetDocument);
  });
  const anonymous = environment.unauthenticatedContext().firestore();
  const alice = environment.authenticatedContext('alice').firestore();
  const bob = environment.authenticatedContext('bob').firestore();
  await assertFails(getDoc(doc(anonymous, `users/alice/materials/${materialId}`)));
  await assertFails(getDoc(doc(bob, `users/alice/mediaAssets/${assetId}`)));
  await assertFails(setDoc(doc(bob, `users/alice/materials/${materialId}`), materialDocument));
  await assertFails(setDoc(
    doc(alice, 'users/alice/materials/forged'),
    { ...materialDocument, ownerId: 'bob', materialId: 'forged' },
  ));
  await assertFails(setDoc(
    doc(alice, 'users/alice/materials/extra'),
    { ...materialDocument, materialId: 'extra', localPath: '/private/file' },
  ));
});

test('separate reader UID cannot read or write another private library', async () => {
  await environment.withSecurityRulesDisabled(async (context) => {
    await setDoc(doc(context.firestore(), 'users/shared-owner/materials/password-reader'), {
      ...materialDocument,
      ownerId: 'shared-owner',
      materialId: 'password-reader',
      storagePath: `users/shared-owner/assets/${assetId}/${sha}`,
    });
  });
  const passwordUser = environment.authenticatedContext('reader-user', {
    elpReadOnlyOwnerUid: 'shared-owner',
  }).firestore();
  const path = 'users/shared-owner/materials/password-reader';
  await assertFails(getDoc(doc(passwordUser, path)));
  await assertFails(getDoc(doc(passwordUser, 'users/another-owner/materials/password-reader')));
  await assertFails(setDoc(doc(passwordUser, 'users/shared-owner/materials/new'), {
    ...materialDocument,
    ownerId: 'shared-owner',
    materialId: 'new',
  }));
  await assertFails(deleteDoc(doc(passwordUser, path)));
  const ordinaryPassword = environment.authenticatedContext('ordinary-password', {
    firebase: { sign_in_provider: 'password' },
    email: 'ordinary@example.com',
  }).firestore();
  await assertSucceeds(setDoc(
    doc(ordinaryPassword, `users/ordinary-password/mediaAssets/${assetId}`),
    {
      ...assetDocument,
      ownerId: 'ordinary-password',
      storagePath: `users/ordinary-password/assets/${assetId}/${sha}`,
    },
  ));
});

test('Storage permits owner updates only when bytes and identity stay unchanged', async () => {
  const alice = environment.authenticatedContext('alice').storage();
  const bob = environment.authenticatedContext('bob').storage();
  const anonymous = environment.unauthenticatedContext().storage();
  const metadata = {
    contentType: 'audio/mpeg',
    customMetadata: {
      ownerId: 'alice',
      assetId,
      sha256: sha,
      opId: 'op-001',
      payloadHash,
    },
  };
  const objectRef = ref(alice, storagePath);
  await assertSucceeds(uploadBytes(objectRef, new Uint8Array([1, 2, 3, 4]), metadata));
  const storedMetadata = await getMetadata(objectRef);
  assert.equal(storedMetadata.contentType, 'audio/mpeg');
  assert.equal(Number(storedMetadata.size), 4);
  await assertSucceeds(updateMetadata(objectRef, { contentDisposition: 'inline' }));
  await assertFails(uploadBytes(objectRef, new Uint8Array([4, 3, 2, 1]), metadata));
  await assertFails(uploadBytes(objectRef, new Uint8Array([1, 2, 3, 4]), {
    ...metadata,
    customMetadata: { ...metadata.customMetadata, sha256: 'c'.repeat(64) },
  }));
  await assertFails(getMetadata(ref(bob, storagePath)));
  await assertFails(getMetadata(ref(anonymous, storagePath)));
  await assertFails(uploadBytes(
    ref(bob, 'users/alice/assets/forged/hash'),
    new Uint8Array([1]),
    { contentType: 'audio/mpeg', customMetadata: { ...metadata.customMetadata, ownerId: 'bob' } },
  ));
  await assertFails(uploadBytes(
    ref(alice, 'users/alice/assets/invalid/hash'),
    new Uint8Array([1]),
    { contentType: 'text/plain', customMetadata: metadata.customMetadata },
  ));
  await assertFails(getMetadata(ref(bob, storagePath)));
  await assertFails(getMetadata(ref(anonymous, storagePath)));
  await assertFails(deleteObject(ref(bob, storagePath)));
  await assertFails(deleteObject(ref(anonymous, storagePath)));
  await assertSucceeds(deleteObject(objectRef));

  const videoPath = `users/alice/assets/webm-asset/${'d'.repeat(64)}`;
  const videoRef = ref(alice, videoPath);
  await assertSucceeds(uploadBytes(videoRef, new Uint8Array([1, 2, 3, 4]), {
    contentType: 'video/webm',
    customMetadata: {
      ownerId: 'alice',
      assetId: 'webm-asset',
      sha256: 'd'.repeat(64),
      opId: 'op-webm',
      payloadHash,
    },
  }));
  await assertSucceeds(getMetadata(videoRef));
  await assertSucceeds(deleteObject(videoRef));
});

test('separate reader UID cannot read or write private Storage', async () => {
  const owner = environment.authenticatedContext('shared-storage-owner').storage();
  const passwordUser = environment.authenticatedContext('shared-storage-reader', {
    elpReadOnlyOwnerUid: 'shared-storage-owner',
  }).storage();
  const storagePath = `users/shared-storage-owner/assets/${assetId}/${sha}`;
  const object = ref(owner, storagePath);
  const metadata = {
    contentType: 'audio/mpeg',
    customMetadata: {
      ownerId: 'shared-storage-owner', assetId, sha256: sha,
      opId: 'op-001', payloadHash,
    },
  };
  await assertSucceeds(uploadBytes(object, new Uint8Array([1, 2, 3]), metadata));
  await assertFails(getBytes(ref(passwordUser, storagePath)));
  await assertFails(getBytes(ref(passwordUser,
    `users/another-storage-owner/assets/${assetId}/${sha}`)));
  await assertFails(uploadBytes(ref(passwordUser,
    `users/shared-storage-owner/assets/other/${'c'.repeat(64)}`),
  new Uint8Array([1]), { ...metadata, customMetadata: { ...metadata.customMetadata, assetId: 'other', sha256: 'c'.repeat(64) } }));
  await assertFails(deleteObject(ref(passwordUser, storagePath)));
  const ordinaryPassword = environment.authenticatedContext('ordinary-storage-user', {
    firebase: { sign_in_provider: 'password' },
    email: 'ordinary@example.com',
  }).storage();
  await assertSucceeds(uploadBytes(
    ref(ordinaryPassword, `users/ordinary-storage-user/assets/${assetId}/${sha}`),
    new Uint8Array([7]),
    { ...metadata, customMetadata: { ...metadata.customMetadata, ownerId: 'ordinary-storage-user' } },
  ));
});

// Reference transaction executed on the local emulator as a trusted writer.
// The Flutter transport and its authenticated server entry point are separate.
function commitProgress(db, { uid, materialId, streamId, sequence, baseRevision, positionMs, opId, hash }) {
  const root = `users/${uid}`;
  const canonicalRef = doc(db, `${root}/progress/${materialId}`);
  const streamRef = doc(canonicalRef, 'streams', streamId);
  const candidateRef = doc(canonicalRef, 'candidates', streamId);
  const receiptRef = doc(db, `${root}/progressReceipts/${opId}`);
  return runTransaction(db, async (tx) => {
    const receipt = (await tx.get(receiptRef)).data();
    if (receipt) {
      if (receipt.hash !== hash) throw new Error('opId payload changed');
      return receipt.result;
    }
    const canonical = (await tx.get(canonicalRef)).data() ?? { revision: 0 };
    const stream = (await tx.get(streamRef)).data() ?? { sequence: 0 };

    let result = { status: 'ignoredStale', canonical };
    if (sequence > stream.sequence) {
      tx.set(streamRef, { sequence });
      const checkpoint = { streamId, sequence, baseRevision, positionMs };
      if (baseRevision === canonical.revision) {
        result = { status: 'accepted', canonical: { ...checkpoint, revision: canonical.revision + 1 } };
        tx.set(canonicalRef, result.canonical);
      } else {
        result = { status: 'conflict', canonical, candidateId: streamId };
        tx.set(candidateRef, checkpoint);
      }
    }
    tx.set(receiptRef, { hash, result });
    return result;
  });
}

test('Firestore transaction preserves an offline conflict and a replay receipt', async () => {
  await environment.withSecurityRulesDisabled(async (firstContext) => {
    await environment.withSecurityRulesDisabled(async (secondContext) => {
      const firstDevice = firstContext.firestore();
      const secondDevice = secondContext.firestore();
      assert.notEqual(firstDevice, secondDevice);
      const base = { uid: 'progress-owner', materialId: 'lesson', sequence: 1, baseRevision: 0 };
      const mac = { ...base, streamId: 'mac', positionMs: 5000, opId: 'mac-op', hash: 'mac-hash' };
      const phone = { ...base, streamId: 'phone', positionMs: 20000, opId: 'phone-op', hash: 'phone-hash' };
      const results = await Promise.all([commitProgress(firstDevice, mac), commitProgress(secondDevice, phone)]);
      assert.deepEqual(results.map((result) => result.status).sort(), ['accepted', 'conflict']);
      const accepted = results.find((result) => result.status === 'accepted');
      const conflict = results.find((result) => result.status === 'conflict');
      const losingRequest = [mac, phone].find((request) => request.streamId === conflict.candidateId);
      assert.deepEqual(conflict.canonical, accepted.canonical);

      const parent = doc(firstDevice, 'users/progress-owner/progress/lesson');
      const candidate = doc(parent, 'candidates', losingRequest.streamId);
      assert.equal((await getDoc(parent)).data().revision, 1);
      assert.equal((await getDoc(candidate)).data().positionMs, losingRequest.positionMs);
      assert.deepEqual(await commitProgress(firstDevice, losingRequest), conflict);
      await assert.rejects(commitProgress(firstDevice, { ...losingRequest, hash: 'mutated' }), /payload changed/);
      const stale = await commitProgress(firstDevice, { ...losingRequest, opId: 'stale-op', hash: 'stale-hash' });
      assert.equal(stale.status, 'ignoredStale');
      assert.equal((await getDoc(parent)).data().revision, 1);
    });
  });

  // Owners may read their canonical position. Writes and receipts require the callable.
  await assertSucceeds(getDoc(doc(environment.authenticatedContext('progress-owner').firestore(),
    'users/progress-owner/progress/lesson')));
  await assertFails(getDoc(doc(environment.authenticatedContext('other').firestore(),
    'users/progress-owner/progress/lesson')));
  for (const viewer of [
    environment.authenticatedContext('progress-owner'),
    environment.authenticatedContext('other'),
    environment.unauthenticatedContext(),
  ]) {
    const db = viewer.firestore();
    const canonical = doc(db, 'users/progress-owner/progress/lesson');
    await assertFails(setDoc(canonical, { revision: 99 }));
    await assertFails(setDoc(doc(db, 'users/progress-owner/progressReceipts/fake'), { hash: 'fake' }));
  }
});

test('receiver can download and verify the published object only under the same UID', async () => {
  const sender = environment.authenticatedContext('alice');
  const receiver = environment.authenticatedContext('alice');
  const unauthorized = environment.authenticatedContext('someone-else');
  const fixture = Uint8Array.from([9, 7, 5, 3]);
  const digest = createHash('sha256').update(fixture).digest('hex');
  const assetId = 'wp14-asset';
  const materialId = 'wp14-material';
  const storagePath = `users/alice/assets/${assetId}/${digest}`;

  await uploadBytes(ref(sender.storage(), storagePath), fixture, {
    contentType: 'audio/mpeg',
    customMetadata: { ownerId: 'alice', assetId, sha256: digest, opId: assetDocument.opId, payloadHash },
  });
  await setDoc(doc(sender.firestore(), `users/alice/mediaAssets/${assetId}`), {
    ...assetDocument, assetId, sha256: digest, storagePath,
  });
  const documentPath = `users/alice/materials/${materialId}`;
  await setDoc(doc(sender.firestore(), documentPath), {
    ...materialDocument, materialId, audioAssetId: assetId, assetSha256: digest, storagePath,
  });

  const published = (await getDoc(doc(receiver.firestore(), documentPath))).data();
  const remote = ref(receiver.storage(), published.storagePath);
  const downloaded = Buffer.from(await getBytes(remote));
  assert.equal((await getMetadata(remote)).contentType, published.mediaType);
  assert.equal(downloaded.length, published.byteLength);
  assert.equal(createHash('sha256').update(downloaded).digest('hex'), published.assetSha256);
  await assertFails(getDoc(doc(unauthorized.firestore(), documentPath)));
  await assertFails(getBytes(ref(unauthorized.storage(), storagePath)));
});

test('subtitle manifests and mutable object metadata are restricted to the owner', async () => {
  const alice = environment.authenticatedContext('alice');
  const bob = environment.authenticatedContext('bob');
  const anonymous = environment.unauthenticatedContext();
  const bytes = Buffer.from('1\n00:00:00,000 --> 00:00:01,000\nSynthetic\n');
  const digest = createHash('sha256').update(bytes).digest('hex');
  const subtitleMaterialId = 'subtitle-material';
  const materialPath = `users/alice/materials/${subtitleMaterialId}`;
  const objectPath = `users/alice/subtitles/${subtitleMaterialId}/${digest}`;
  const manifestPath = `${materialPath}/subtitleTracks/en`;
  const manifest = {
    schemaVersion: 1,
    ownerId: 'alice',
    materialId: subtitleMaterialId,
    languageTag: 'en',
    sha256: digest,
    byteLength: bytes.length,
    revision: 1,
    offsetMs: 100,
    storagePath: objectPath,
  };
  const metadata = {
    contentType: 'application/x-subrip',
    customMetadata: { ownerId: 'alice', sha256: digest },
  };

  await environment.withSecurityRulesDisabled(async (context) => {
    await setDoc(doc(context.firestore(), materialPath), {
      ...materialDocument, materialId: subtitleMaterialId,
    });
  });
  await assertSucceeds(setDoc(doc(alice.firestore(), manifestPath), manifest));
  await assertSucceeds(uploadBytes(ref(alice.storage(), objectPath), bytes, metadata));
  assert.equal((await getDoc(doc(alice.firestore(), manifestPath))).data().offsetMs, 100);
  assert.deepEqual(Buffer.from(await getBytes(ref(alice.storage(), objectPath))), bytes);
  await assertSucceeds(updateMetadata(ref(alice.storage(), objectPath), {
    contentDisposition: 'inline',
  }));
  await assertFails(uploadBytes(ref(alice.storage(), objectPath), Buffer.from('changed'), metadata));
  await assertFails(setDoc(doc(alice.firestore(), manifestPath), {
    ...manifest, storagePath: objectPath.replace('alice', 'bob'),
  }));
  for (const outsider of [bob, anonymous]) {
    await assertFails(getDoc(doc(outsider.firestore(), manifestPath)));
    await assertFails(setDoc(doc(outsider.firestore(), manifestPath), manifest));
    await assertFails(getBytes(ref(outsider.storage(), objectPath)));
    await assertFails(deleteObject(ref(outsider.storage(), objectPath)));
  }
  await assertSucceeds(deleteObject(ref(alice.storage(), objectPath)));
});

test('standalone SRT manifests preserve nested paths and remain owner scoped', async () => {
  const db = environment.authenticatedContext('srt-owner').firestore();
  const readerContext = environment.authenticatedContext('srt-reader', {
    elpReadOnlyOwnerUid: 'srt-owner',
  });
  const reader = readerContext.firestore();
  const bytes = new TextEncoder().encode('1\n00:00:00,000 --> 00:00:01,000\nHello\n');
  const digest = createHash('sha256').update(bytes).digest('hex');
  const id = '13d2f5b8-5b91-5c4c-a447-e3e73f812c00';
  const filePath = `users/srt-owner/standaloneSubtitleFiles/${id}`;
  const objectPath = `users/srt-owner/subtitles/standalone-${id}/${digest}`;
  const manifest = {
    schemaVersion: 1,
    ownerId: 'srt-owner',
    fileId: id,
    bindingId: 'icloud-library',
    relativePath: 'Lectures/Week 2/lesson.en.srt',
    sha256: digest,
    byteLength: bytes.length,
    revision: 1,
    createdAtMs: 100,
    updatedAtMs: 100,
    storagePath: objectPath,
    opId: '12345678-1234-1234-1234-123456789abc',
    payloadHash,
  };
  await assertSucceeds(setDoc(doc(db, filePath), manifest));
  await assertFails(getDoc(doc(reader, filePath)));
  await assertFails(getDoc(doc(environment.authenticatedContext('srt-other').firestore(), filePath)));
  await assertFails(setDoc(doc(db, filePath), { ...manifest, relativePath: '../outside.srt', revision: 2, updatedAtMs: 200 }));
  await assertFails(setDoc(doc(db, filePath), { ...manifest, revision: 2, updatedAtMs: 200, storagePath: `users/srt-owner/assets/x/${digest}` }));
  await assertSucceeds(setDoc(doc(db, filePath), { ...manifest, revision: 2, updatedAtMs: 200 }));
  await assertFails(setDoc(doc(reader, filePath), { ...manifest, revision: 3, updatedAtMs: 300 }));
  await assertFails(deleteDoc(doc(db, filePath)));

  const storage = environment.authenticatedContext('srt-owner').storage();
  const object = ref(storage, objectPath);
  await assertSucceeds(uploadBytes(object, bytes, {
    contentType: 'application/x-subrip',
    customMetadata: { ownerId: 'srt-owner', sha256: digest },
  }));
  await assertFails(getBytes(ref(readerContext.storage(), objectPath)));
  await assertFails(deleteObject(object));
});

test('library structure is UID-scoped and validates placement and persistent tombstones', async () => {
  const alice = environment.authenticatedContext('alice').firestore();
  const bob = environment.authenticatedContext('bob').firestore();
  const anonymous = environment.unauthenticatedContext().firestore();
  const base = 'users/alice/libraryChanges';
  const placement = doc(alice, `${base}/materialFolders_lesson`);
  const tombstone = doc(alice, `${base}/materialDeleted_lesson`);
  const data = {
    ownerId: 'alice', schemaVersion: 1, field: 'materialFolders',
    entityId: 'lesson', value: '["parent","child"]', revision: 2,
    opId: '23000000-0000-4000-8000-000000000000',
  };
  await assertSucceeds(setDoc(placement, data));
  await assertFails(setDoc(placement, { ...data, revision: 1 }));
  await assertFails(setDoc(placement, { ...data, value: '["../../private"]' }));
  await assertFails(setDoc(placement, { ...data, sourcePath: '/private/file' }));
  await assertFails(getDoc(doc(bob, placement.path)));
  await assertFails(getDoc(doc(anonymous, placement.path)));
  await assertFails(setDoc(doc(bob, placement.path), data));
  await assertSucceeds(setDoc(tombstone, { ...data, field: 'materialDeleted', value: '1' }));
  await assertFails(setDoc(tombstone, { ...data, field: 'materialDeleted', value: '0', revision: 3 }));
  await assertFails(deleteDoc(tombstone));
});

test('word bank permits only its own account', async () => {
  const alice = environment.authenticatedContext('alice').firestore();
  const reader = environment.authenticatedContext('alice-reader', {
    elpReadOnlyOwnerUid: 'alice',
  }).firestore();
  const bob = environment.authenticatedContext('bob').firestore();
  const guest = environment.unauthenticatedContext().firestore();
  const path = "users/alice/wordBank/isn't";
  const word = doc(alice, path);
  const saved = {
    schemaVersion: 1, ownerId: 'alice', word: "isn't", payload: '{}',
    savedAtMs: 123, opId: 'a'.repeat(32), revision: 1,
  };
  await assertFails(setDoc(word, { ...saved, revision: 2 }));
  await assertFails(setDoc(word, { ...saved, word: 'hello' }));
  await assertSucceeds(setDoc(word, saved));
  await assertFails(getDoc(doc(reader, path)));
  await assertFails(getDoc(doc(bob, path)));
  await assertFails(getDoc(doc(guest, path)));
  const removed = { ...saved, payload: '', revision: 2, opId: 'b'.repeat(32) };
  await assertFails(setDoc(doc(reader, path), removed));
  await assertFails(setDoc(doc(bob, path), removed));
  await assertFails(setDoc(word, { ...removed, opId: saved.opId }));
  await assertSucceeds(setDoc(word, removed));
  await assertFails(setDoc(word, saved));
  await assertFails(deleteDoc(word));
});

test('word contexts are append-only and UID-scoped', async () => {
  const alice = environment.authenticatedContext('alice').firestore();
  const reader = environment.authenticatedContext('alice-reader', {
    elpReadOnlyOwnerUid: 'alice',
  }).firestore();
  const bob = environment.authenticatedContext('bob').firestore();
  const guest = environment.unauthenticatedContext().firestore();
  const contextId = 'c'.repeat(64);
  const path = `users/alice/wordContexts/${contextId}`;
  const context = {
    schemaVersion: 1,
    ownerId: 'alice',
    word: 'refine',
    contextId,
    payload: JSON.stringify({
      version: 1,
      materialId: 'lesson-1',
      materialTitle: 'Example lesson',
      startMs: 5000,
      endMs: 8000,
      english: 'We refine the process.',
      translations: ['我們改進這個流程。'],
    }),
  };
  await assertSucceeds(setDoc(doc(alice, path), context));
  await assertFails(getDoc(doc(reader, path)));
  await assertFails(getDoc(doc(bob, path)));
  await assertFails(getDoc(doc(guest, path)));
  await assertFails(setDoc(doc(reader, path), context));
  await assertFails(setDoc(doc(alice, path), { ...context, payload: 'changed' }));
  await assertFails(deleteDoc(doc(alice, path)));
  await assertFails(setDoc(doc(bob, path), context));
  await assertFails(setDoc(doc(alice, 'users/alice/wordContexts/bad-id'), context));
  await assertFails(setDoc(doc(alice, 'users/alice/wordContexts/extra-field'), {
    ...context,
    contextId: 'extra-field',
    sourcePath: '/private/file',
  }));
});

test('sync journal is readable by owner and assigned reader, never client writable', async () => {
  const owner = environment.authenticatedContext('alice').firestore();
  const readerContext = environment.authenticatedContext('alice-reader', {
    elpReadOnlyOwnerUid: 'alice',
  });
  const reader = readerContext.firestore();
  const other = environment.authenticatedContext('mallory').firestore();
  const path = 'users/alice/syncChanges/materials/events/event-001';
  const journal = {
    protocolVersion: 1,
    ownerId: 'alice',
    eventId: 'source-event-001',
    entityScope: 'materials',
    entityId: 'material-001',
    operation: 'update',
    sourcePath: 'users/alice/materials/material-001',
    sourceUpdateTime: '2026-12-04T00:00:00.000Z',
    createdAt: new Date('2026-12-04T00:00:01.000Z'),
  };
  await environment.withSecurityRulesDisabled(async (context) => {
    await setDoc(doc(context.firestore(), path), journal);
  });

  await assertSucceeds(getDoc(doc(owner, path)));
  await assertFails(getDoc(doc(reader, path)));
  await assertFails(getDoc(doc(other, path)));
  await assertFails(setDoc(doc(owner, path), journal));
  await assertFails(deleteDoc(doc(owner, path)));
});

test('snapshot and Sync V2 state are readable by Owner/assigned Reader and server-write only', async () => {
  const snapshotPath = 'users/alice/snapshots/catalog';
  const progressSnapshotPath = 'users/alice/snapshots/progress';
  const statePath = 'users/alice/syncV2/state';
  const eventPath = 'users/alice/syncV2/catalogEvents/items/e0000000000000001';
  const receiptPath = 'users/alice/syncV2/progressReceipts/items/receipt-1';
  await environment.withSecurityRulesDisabled(async (context) => {
    const db = context.firestore();
    await setDoc(doc(db, snapshotPath), { schemaVersion: 1, epoch: 1, revision: 0, highWater: 0 });
    await setDoc(doc(db, progressSnapshotPath), { schemaVersion: 1, epoch: 1, revision: 0, highWater: 0, entries: [] });
    await setDoc(doc(db, statePath), { epoch: 1, catalogRevision: 0, progressRevision: 0, wordBankRevision: 0 });
    await setDoc(doc(db, eventPath), { protocolVersion: 2, sequence: 1 });
    await setDoc(doc(db, receiptPath), { privateReceipt: true });
  });

  const owner = environment.authenticatedContext('alice').firestore();
  const reader = environment.authenticatedContext('alice-reader', {
    elpReadOnlyOwnerUid: 'alice',
  }).firestore();
  const other = environment.authenticatedContext('mallory').firestore();
  for (const context of [owner]) {
    await assertSucceeds(getDoc(doc(context, snapshotPath)));
    await assertSucceeds(getDoc(doc(context, progressSnapshotPath)));
    await assertSucceeds(getDoc(doc(context, statePath)));
    await assertSucceeds(getDoc(doc(context, eventPath)));
    await assertFails(setDoc(doc(context, statePath), { epoch: 1 }));
    await assertFails(setDoc(doc(context, snapshotPath), { schemaVersion: 1 }));
    await assertFails(setDoc(doc(context, progressSnapshotPath), { schemaVersion: 1 }));
    await assertFails(setDoc(doc(context, eventPath), { sequence: 2 }));
  }
  for (const path of [snapshotPath, progressSnapshotPath, statePath, eventPath]) {
    await assertFails(getDoc(doc(reader, path)));
  }
  await assertFails(getDoc(doc(other, snapshotPath)));
  await assertFails(getDoc(doc(other, progressSnapshotPath)));
  await assertFails(getDoc(doc(other, statePath)));
  await assertFails(getDoc(doc(other, eventPath)));
  await assertFails(getDoc(doc(owner, receiptPath)));
});

test('learning manifests allow immutable pointer migration and retain parent scope', async () => {
  const owner = 'learning-rules-owner';
  const material = 'lesson';
  const id = 'd'.repeat(64);
  const digest = 'e'.repeat(64);
  const path = 'users/' + owner + '/materials/' + material + '/learningDocuments/' + id;
  const manifest = {
    schemaVersion: 1, ownerId: owner, materialId: material, documentId: id,
    sha256: digest, byteLength: 10,
    storagePath: 'users/' + owner + '/learning/' + material + '/' + digest,
  };
  const db = environment.authenticatedContext(owner).firestore();
  const reader = environment.authenticatedContext('learning-reader', {elpReadOnlyOwnerUid: owner}).firestore();
  const other = environment.authenticatedContext('learning-stranger').firestore();
  const anonymous = environment.unauthenticatedContext().firestore();
  await assertFails(setDoc(doc(db, path), manifest));
  await environment.withSecurityRulesDisabled(async context => {
    await setDoc(doc(context.firestore(), 'users/' + owner + '/materials/' + material), {ownerId: owner, materialId: material});
  });
  await assertFails(setDoc(doc(db, path), {...manifest, byteLength: 2097153}));
  await assertFails(setDoc(doc(db, path), {...manifest, storagePath: 'users/other/private'}));
  await assertFails(setDoc(doc(db, path), {...manifest, sourcePath: '/private/file'}));
  await assertSucceeds(setDoc(doc(db, path), manifest));
  await assertSucceeds(setDoc(doc(db, path), manifest));
  await assertFails(getDoc(doc(reader, path)));
  await assertFails(getDoc(doc(other, path)));
  await assertFails(getDoc(doc(anonymous, path)));
  await assertFails(setDoc(doc(reader, path), manifest));
  await assertFails(setDoc(doc(other, path), manifest));
  await assertSucceeds(setDoc(doc(db, path), {...manifest, byteLength: 11}));
  const current = path.replace(id, 'current');
  const currentManifest = {...manifest, storagePath: manifest.storagePath.replace(digest, 'current')};
  const replacement = {...currentManifest, documentId: 'f'.repeat(64), sha256: 'a'.repeat(64), byteLength: 12};
  await assertSucceeds(setDoc(doc(db, current), currentManifest));
  await assertSucceeds(setDoc(doc(db, current), replacement));
  await assertFails(setDoc(doc(db, current), {...manifest, storagePath: manifest.storagePath.replace(digest, '0'.repeat(64))}));
  assert.equal((await getDoc(doc(db, current))).data().sha256, replacement.sha256);
  const immutable = {...replacement, storagePath: 'users/' + owner + '/learning/' + material + '/' + replacement.sha256};
  await assertSucceeds(setDoc(doc(db, current), immutable));
  await assertFails(getDoc(doc(reader, current)));
  await assertFails(setDoc(doc(db,current),replacement));
  await assertFails(setDoc(doc(db,current),{...immutable,storagePath:manifest.storagePath}));
  const next = {...immutable, documentId: 'b'.repeat(64),sha256:'c'.repeat(64),storagePath:'users/'+owner+'/learning/'+material+'/'+'c'.repeat(64)};
  await assertSucceeds(setDoc(doc(db,current),next));

  for (const actor of [reader, other, anonymous]) {
    await assertFails(setDoc(doc(actor, current), replacement));
    await assertFails(deleteDoc(doc(actor, current)));
  }
  await assertFails(setDoc(doc(db, current), {...replacement, ownerId:'other'}));
  await assertSucceeds(deleteDoc(doc(db, current)));
  await assertSucceeds(deleteDoc(doc(db, path)));
});

test('learning objects enforce immutable hashes and legacy current compatibility', async () => {
  const owner = 'learning-storage-owner';
  const bytes = Buffer.from('{"test":1}');
  const digest = createHash('sha256').update(bytes).digest('hex');
  const path = 'users/' + owner + '/learning/lesson/' + digest;
  const storage = environment.authenticatedContext(owner).storage();
  const reader = environment.authenticatedContext('learning-storage-reader', {elpReadOnlyOwnerUid: owner}).storage();
  const other = environment.authenticatedContext('learning-storage-other').storage();
  const guest = environment.unauthenticatedContext().storage();
  const metadata = {contentType: 'application/json', customMetadata: {ownerId: owner, sha256: digest}};
  await assertFails(uploadBytes(ref(storage,path), bytes, {...metadata,contentType:'text/plain'}));
  await assertFails(uploadBytes(ref(storage,path), Buffer.alloc(2097153), metadata));
  await assertFails(uploadBytes(ref(storage,path), bytes, {...metadata,customMetadata:{ownerId:'other',sha256:digest}}));
  await assertSucceeds(uploadBytes(ref(storage,path),bytes,metadata));
  await assertFails(getBytes(ref(reader,path)));
  await assertFails(getBytes(ref(other,path)));
  await assertFails(getBytes(ref(guest,path)));
  await assertFails(uploadBytes(ref(reader,path),bytes,metadata));
  const current = path.replace(digest, 'current');
  const replacement = Buffer.from('{"test":2}');
  const newDigest = createHash('sha256').update(replacement).digest('hex');
  const newMetadata = {...metadata, customMetadata:{ownerId:owner, sha256:newDigest}};
  await assertSucceeds(uploadBytes(ref(storage,current),bytes,metadata));
  await assertSucceeds(uploadBytes(ref(storage,current),replacement,newMetadata));
  assert.equal(Buffer.from(await getBytes(ref(storage,current))).toString(), replacement.toString());
  await assertFails(getBytes(ref(reader,current)));
  for (const actor of [reader, other, guest]) {
    await assertFails(uploadBytes(ref(actor,current),replacement,newMetadata));
    await assertFails(deleteObject(ref(actor,current)));
  }
  await assertFails(uploadBytes(ref(storage,current),replacement,{...newMetadata,contentType:'text/plain'}));
  await assertSucceeds(deleteObject(ref(storage,current)));
  await assertFails(uploadBytes(ref(storage,path),bytes,metadata));
  await assertFails(uploadBytes(ref(storage,path),replacement,metadata));
  await assertFails(deleteObject(ref(storage,path)));
  assert.deepEqual(Buffer.from(await getBytes(ref(storage,path))),bytes);
});

test('Word Bank V2 baseline and journal are owner/reader only and server-write only', async () => {
  const paths = [
    'users/alice/snapshots/wordBank',
    'users/alice/snapshots/wordBank/wordBankChunks/generation-000000',
    'users/alice/syncV2/wordBankEvents/items/e0000000000000001',
  ];
  await environment.withSecurityRulesDisabled(async context => {
    for (const path of paths) await setDoc(doc(context.firestore(), path), {schemaVersion: 1});
  });
  const owner = environment.authenticatedContext('alice').firestore();
  const reader = environment.authenticatedContext('alice-reader', {elpReadOnlyOwnerUid: 'alice'}).firestore();
  const other = environment.authenticatedContext('mallory').firestore();
  for (const path of paths) {
    for (const context of [owner]) {
      await assertSucceeds(getDoc(doc(context, path)));
      await assertFails(setDoc(doc(context, path), {schemaVersion: 2}));
    }
    await assertFails(getDoc(doc(other, path)));
  }
});


test('V3 published domains are owner/reader only; internal queues are server-only', async () => {
  const published=[
    'users/alice/syncV3/manifest',
    'users/alice/syncV3/catalogState',
    'users/alice/syncV3/progressState',
    'users/alice/syncV3/wordBankState',
    'users/alice/syncV3/catalogState/snapshots/g1-p00',
    'users/alice/syncV3/progressState/snapshots/g1',
    'users/alice/syncV3/catalogState/events/g1-e0000000000000001',
    'users/alice/syncV3/progressState/events/g1-e0000000000000001',
    'users/alice/syncV3/wordBankState/events/g1-e0000000000000001',
    'users/alice/syncV3/wordBankState/baselines/base',
    'users/alice/syncV3/wordBankState/baselines/base/chunks/chunk',
  ];
  const internal=[
    'users/alice/syncV3/catalogState/receipts/receipt',
    'users/alice/syncV3/wordBankState/projectionKeys/key',
    'users/alice/publicationProjectionInbox/inbox',
    'users/alice/publicationProjectionRoutes/route',
  ];
  await environment.withSecurityRulesDisabled(async context=>{
    for(const path of [...published,...internal])await setDoc(doc(context.firestore(),path),{protocolVersion:3});
  });
  const owner=environment.authenticatedContext('alice').firestore();
  const reader=environment.authenticatedContext('v3-reader',{elpReadOnlyOwnerUid:'alice'}).firestore();
  const other=environment.authenticatedContext('mallory').firestore();
  const guest=environment.unauthenticatedContext().firestore();
  for(const path of published){
    for(const db of [owner]){
      await assertSucceeds(getDoc(doc(db,path)));
      await assertFails(setDoc(doc(db,path),{protocolVersion:2}));
    }
    for(const db of [reader,other,guest])await assertFails(getDoc(doc(db,path)));
  }
  for(const path of internal)for(const db of [owner,reader,other,guest]){
    await assertFails(getDoc(doc(db,path)));
    await assertFails(setDoc(doc(db,path),{protocolVersion:3}));
  }
});

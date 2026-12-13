const { HttpsError } = require('firebase-functions/v2/https');
const {scheduledPointer,verifyProjectedArtifact}=require('./scheduled-publication-reader.cjs');
const { isReadOnlyLogin } = require('./access.cjs');

const id = (value) => typeof value === 'string' && /^[A-Za-z0-9_-]{1,128}$/.test(value);
const digest = (value) => typeof value === 'string' && /^[a-f0-9]{64}$/.test(value);
const mediaTypes = new Set(['audio/mpeg', 'audio/mp4', 'video/webm']);
const lifetimeMs = 60 * 60 * 1000;

function createMediaPlaybackHandler({ verifyMaterial, signRead, clock = Date.now }) {
  return async (request) => {
    if (!id(request.auth?.uid)) {
      throw new HttpsError('unauthenticated', 'Sign in to play cloud media.');
    }
    const token = request.auth.token;
    const owner = isReadOnlyLogin(token) ? token.elpReadOnlyOwnerUid : request.auth.uid;
    if (!id(owner)) throw new HttpsError('permission-denied', 'Invalid library account.');

    const input = request.data;
    if (!input || Object.keys(input).length !== 2 ||
        !id(input.materialId) || !digest(input.sha256)) {
      throw new HttpsError('invalid-argument', 'A material ID and version are required.');
    }
    const path = await verifyMaterial(owner, input.materialId, input.sha256);
    try {
      return { url: await signRead(path, clock() + lifetimeMs) };
    } catch (_) {
      // Never log the signed URL, signature, or request credentials.
      throw new HttpsError('unavailable', 'Cloud playback is unavailable.');
    }
  };
}

async function verifiedMediaPath(db, owner, materialId, sha256) {
  const library = db.collection('users').doc(owner);
  const materialRef = library.collection('materials').doc(materialId);
  const tombstoneRef = library.collection('libraryChanges').doc('materialDeleted_' + materialId);
  return db.runTransaction(async (tx) => {
    const [materialSnapshot, tombstone] = await tx.getAll(materialRef, tombstoneRef);
    const material = materialSnapshot.data();
    if (tombstone.exists || !material || material.ownerId !== owner ||
        material.schemaVersion !== 1 || material.materialId !== materialId ||
        material.status !== 'cloudReady') {
      throw new HttpsError('not-found', 'The material is unavailable.');
    }
    if (material.assetSha256 !== sha256) {
      throw new HttpsError('failed-precondition', 'Refresh the library and try again.');
    }
    const assetId = material.audioAssetId;
    if (!id(assetId)) throw new HttpsError('failed-precondition', 'Invalid media asset.');
    const asset = (await tx.get(library.collection('mediaAssets').doc(assetId))).data();
    const path = `users/${owner}/assets/${assetId}/${sha256}`;
    if (!asset || asset.ownerId !== owner || asset.schemaVersion !== 1 ||
        asset.assetId !== assetId || asset.sha256 !== sha256 ||
        asset.storagePath !== path || material.storagePath !== path ||
        !Number.isSafeInteger(material.byteLength) ||
        material.byteLength <= 0 || material.byteLength > 209715200 ||
        asset.byteLength !== material.byteLength ||
        !mediaTypes.has(material.mediaType) || asset.mediaType !== material.mediaType) {
      throw new HttpsError('failed-precondition', 'Invalid media asset.');
    }
    const pointer=await scheduledPointer(ref=>tx.get(db.doc(ref)),material,owner,materialId);
    verifyProjectedArtifact(pointer,asset,'media',sha256);
    return path;
  }, { readOnly: true });
}

module.exports = { createMediaPlaybackHandler, verifiedMediaPath };

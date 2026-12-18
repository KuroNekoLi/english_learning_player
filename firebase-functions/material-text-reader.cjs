const { createHash } = require('node:crypto');
const {scheduledPointer,verifyProjectedArtifact}=require('./scheduled-publication-reader.cjs');
const { TextDecoder } = require('node:util');
const { HttpsError } = require('firebase-functions/v2/https');
const { isReadOnlyLogin } = require('./access.cjs');

const id = (value) => typeof value === 'string' && /^[A-Za-z0-9_-]{1,128}$/.test(value);
const digestValue = (value) => typeof value === 'string' && /^[a-f0-9]{64}$/.test(value);
const ownerFor = (request) => {
  const uid = request.auth?.uid;
  if (!id(uid)) throw new HttpsError('unauthenticated', 'Sign in to read cloud files.');
  const owner = isReadOnlyLogin(request.auth.token)
    ? request.auth.token.elpReadOnlyOwnerUid
    : uid;
  if (!id(owner)) throw new HttpsError('permission-denied', 'Invalid library account.');
  return owner;
};

const isValidPlatformTextPath = (storagePath, kindDir, materialId, allowedSuffixes) => {
  if (typeof storagePath !== 'string') return false;
  const parts = storagePath.split('/');
  if (parts.length === 4 && parts[0] === 'platform' && parts[1] === kindDir && parts[2] === materialId) {
    return allowedSuffixes.includes(parts[3]);
  }
  return parts.length === 5 &&
    parts[0] === 'users' &&
    id(parts[1]) &&
    parts[2] === kindDir &&
    parts[3] === materialId &&
    allowedSuffixes.includes(parts[4]);
};

function createMaterialTextReader({ db, bucket }) {
  return async (request) => {
    const uid = request.auth?.uid;
    if (!id(uid)) throw new HttpsError('unauthenticated', 'Sign in to read cloud files.');
    const input = request.data;
    const keys = input && typeof input === 'object' && !Array.isArray(input) ? Object.keys(input) : null;
    if (!keys ||
        keys.some((k) => !['kind', 'materialId', 'sha256', 'scope'].includes(k)) ||
        !['subtitle', 'learning'].includes(input.kind) ||
        !id(input.materialId) ||
        !digestValue(input.sha256) ||
        ('scope' in input && input.scope !== 'platform' && input.scope !== 'private')) {
      throw new HttpsError('invalid-argument', 'Invalid material text request.');
    }

    const resolveScoped = async (scope) => {
      const targetOwner = scope === 'platform'
        ? 'platform'
        : ownerFor(request);
      const rootPath = scope === 'platform' ? 'platformCatalog/v1' : `users/${targetOwner}`;
      const materialRef = db.doc(`${rootPath}/materials/${input.materialId}`);
      const tombstoneRef = db.doc(`${rootPath}/libraryChanges/materialDeleted_${input.materialId}`);
      const [materialSnapshot, tombstone] = await Promise.all([materialRef.get(), tombstoneRef.get()]);
      const material = materialSnapshot.data();
      if (tombstone.exists || !material || material.ownerId !== targetOwner ||
          material.materialId !== input.materialId ||
          material.schemaVersion !== 1 || material.status !== 'cloudReady') {
        throw new HttpsError('not-found', 'The material is unavailable.');
      }

      let manifest;
      if (input.kind === 'subtitle') {
        const tracks = await materialRef.collection('subtitleTracks')
          .where('sha256', '==', input.sha256).limit(1).get();
        manifest = tracks.docs[0]?.data();
        const validPath = scope === 'platform'
          ? isValidPlatformTextPath(manifest?.storagePath, 'subtitles', input.materialId, [input.sha256])
          : manifest?.storagePath === `users/${targetOwner}/subtitles/${input.materialId}/${input.sha256}`;
        if (!manifest || manifest.ownerId !== targetOwner || manifest.materialId !== input.materialId ||
            !/^(en|zh)(?:-[a-z0-9]{2,8})*$/.test(manifest.languageTag || '') ||
            !validPath ||
            !Number.isSafeInteger(manifest.byteLength) || manifest.byteLength <= 0 ||
            manifest.byteLength > 2 * 1024 * 1024) {
          throw new HttpsError('not-found', 'The subtitle is unavailable.');
        }
      } else {
        const learningSnapshot = await materialRef.collection('learningDocuments').doc('current').get();
        manifest = learningSnapshot.data();
        const validPath = scope === 'platform'
          ? isValidPlatformTextPath(manifest?.storagePath, 'learning', input.materialId, [input.sha256, 'current'])
          : [input.sha256, 'current'].includes(manifest?.storagePath?.split('/').at(-1)) &&
            manifest?.storagePath === `users/${targetOwner}/learning/${input.materialId}/${manifest?.storagePath?.split('/').at(-1)}`;
        if (!manifest || manifest.ownerId !== targetOwner || manifest.materialId !== input.materialId ||
            manifest.sha256 !== input.sha256 ||
            !validPath ||
            !Number.isSafeInteger(manifest.byteLength) || manifest.byteLength <= 0 ||
            manifest.byteLength > 8 * 1024 * 1024) {
          throw new HttpsError('not-found', 'The learning content is unavailable.');
        }
      }
      return { targetOwner, material, manifest };
    };

    let resolved;
    if (input.scope === 'platform') {
      resolved = await resolveScoped('platform');
    } else if (input.scope === 'private') {
      resolved = await resolveScoped('private');
    } else {
      try {
        resolved = await resolveScoped('private');
      } catch (error) {
        if (error instanceof HttpsError && error.code === 'not-found') {
          resolved = await resolveScoped('platform');
        } else {
          throw error;
        }
      }
    }

    const { targetOwner, material, manifest } = resolved;
    try {
      const pointer=await scheduledPointer(path=>db.doc(path).get(),material,targetOwner,input.materialId);
      verifyProjectedArtifact(pointer,manifest,input.kind,input.sha256);
      const [bytes] = await bucket.file(manifest.storagePath).download({ validation: 'crc32c' });
      if (bytes.length !== manifest.byteLength ||
          createHash('sha256').update(bytes).digest('hex') !== input.sha256) {
        throw new HttpsError('data-loss', 'The stored file does not match its manifest.');
      }
      return {
        text: new TextDecoder('utf-8', { fatal: true }).decode(bytes),
        bytesBase64: Buffer.from(bytes).toString('base64'),
        sha256: input.sha256,
      };
    } catch (error) {
      if (error instanceof HttpsError) throw error;
      if (error?.code === 404) throw new HttpsError('not-found', 'The stored file is missing.');
      if (error instanceof TypeError) throw new HttpsError('data-loss', 'The stored file is not valid UTF-8.');
      throw new HttpsError('unavailable', 'Cloud text is temporarily unavailable.');
    }
  };
}

function createCloudStorageBrowser({ bucket }) {
  return async (request) => {
    const owner = ownerFor(request);
    const input = request.data;
    const root = `users/${owner}`;
    if (!input || Object.keys(input).some((key) => !['prefix', 'pageToken'].includes(key)) ||
        typeof input.prefix !== 'string' || input.prefix.length > 1024 ||
        !(input.prefix === root || input.prefix.startsWith(`${root}/`)) ||
        input.prefix.split('/').some((segment) => segment === '.' || segment === '..') ||
        (input.pageToken != null && (typeof input.pageToken !== 'string' || input.pageToken.length > 4096))) {
      throw new HttpsError('invalid-argument', 'Invalid Storage folder request.');
    }
    try {
      const [files, , response] = await bucket.getFiles({
        prefix: input.prefix.endsWith('/') ? input.prefix : `${input.prefix}/`,
        delimiter: '/', autoPaginate: false, maxResults: 100,
        ...(input.pageToken ? { pageToken: input.pageToken } : {}),
      });
      const prefixes = response?.prefixes || [];
      return {
        prefixes,
        items: files.map((file) => file.name),
        nextPageToken: response?.nextPageToken || null,
      };
    } catch (_) {
      throw new HttpsError('unavailable', 'Cloud Storage listing is temporarily unavailable.');
    }
  };
}

function createCloudStorageUrlReader({ bucket }) {
  return async (request) => {
    const owner = ownerFor(request);
    const input = request.data;
    const root = `users/${owner}/`;
    if (!input || Object.keys(input).length !== 1 || typeof input.path !== 'string' ||
        input.path.length > 1024 || !input.path.startsWith(root) ||
        input.path.split('/').some((segment) => segment === '.' || segment === '..')) {
      throw new HttpsError('invalid-argument', 'Invalid Storage object request.');
    }
    try {
      const file = bucket.file(input.path);
      const [exists] = await file.exists();
      if (!exists) throw new HttpsError('not-found', 'The Storage object is missing.');
      const [url] = await file.getSignedUrl({
        version: 'v4', action: 'read', expires: Date.now() + 15 * 60 * 1000,
      });
      return { url };
    } catch (error) {
      if (error instanceof HttpsError) throw error;
      throw new HttpsError('unavailable', 'The Storage object is temporarily unavailable.');
    }
  };
}

function createCloudStorageTextReader({ bucket }) {
  return async (request) => {
    const owner = ownerFor(request);
    const input = request.data;
    if (!input || Object.keys(input).length !== 2 || typeof input.path !== 'string' ||
        !input.path.startsWith(`users/${owner}/`) || input.path.length > 1024 ||
        !digestValue(input.sha256) || input.path.split('/').some((segment) => segment === '.' || segment === '..')) {
      throw new HttpsError('invalid-argument', 'Invalid cloud text request.');
    }
    try {
      const file = bucket.file(input.path);
      const [metadata] = await file.getMetadata();
      const size = Number(metadata.size);
      if (!Number.isSafeInteger(size) || size <= 0 || size > 8 * 1024 * 1024) {
        throw new HttpsError('failed-precondition', 'The file is too large to preview.');
      }
      const [bytes] = await file.download({ validation: 'crc32c' });
      if (bytes.length !== size || createHash('sha256').update(bytes).digest('hex') !== input.sha256) {
        throw new HttpsError('data-loss', 'The stored file does not match its SHA-256.');
      }
      return { text: new TextDecoder('utf-8', { fatal: true }).decode(bytes), sha256: input.sha256 };
    } catch (error) {
      if (error instanceof HttpsError) throw error;
      if (error?.code === 404) throw new HttpsError('not-found', 'The Storage object is missing.');
      if (error instanceof TypeError) throw new HttpsError('data-loss', 'The stored file is not valid UTF-8.');
      throw new HttpsError('unavailable', 'Cloud text is temporarily unavailable.');
    }
  };
}

module.exports = { createMaterialTextReader, createCloudStorageBrowser, createCloudStorageUrlReader, createCloudStorageTextReader };

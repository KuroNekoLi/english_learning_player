'use strict';

const { TextEncoder } = require('node:util');

const utf8 = new TextEncoder();
const MAX_FIRESTORE_DOCUMENT_BYTES = 1024 * 1024;
const SNAPSHOT_SAFE_BYTES = 700 * 1024;
const SNAPSHOT_SCHEMA_VERSION = 1;
const HASH = /^[a-f0-9]{64}$/;
const ID = /^[A-Za-z0-9_-]{1,128}$/;

function stringBytes(value) {
  return utf8.encode(value).byteLength + 1;
}

function mapBytes(value) {
  let bytes = 0;
  for (const [key, item] of Object.entries(value)) {
    bytes += utf8.encode(key).byteLength + firestoreValueBytes(item);
  }
  return bytes;
}

function firestoreValueBytes(value) {
  if (value === null) return 1;
  if (typeof value === 'string') return stringBytes(value);
  if (typeof value === 'boolean') return 1;
  if (typeof value === 'number' && Number.isFinite(value)) return 8;
  if (Array.isArray(value)) {
    return value.reduce((sum, item) => sum + firestoreValueBytes(item), 0);
  }
  if (value && typeof value === 'object' &&
      !(value instanceof Date) && !Buffer.isBuffer(value)) {
    return mapBytes(value);
  }
  if (value instanceof Date) return 8;
  if (Buffer.isBuffer(value)) return value.byteLength;
  throw new TypeError('Unsupported Firestore value in snapshot size estimate.');
}

/** Approximate the documented Firestore document storage-size calculation. */
function firestoreDocumentSizeBytes(pathSegments, fields) {
  if (!Array.isArray(pathSegments) || pathSegments.length === 0 ||
      pathSegments.length % 2 !== 0) {
    throw new TypeError('A Firestore document path must have an even segment count.');
  }
  const documentNameBytes = pathSegments.reduce(
    (sum, segment) => sum + utf8.encode(segment).byteLength,
    16,
  );
  return documentNameBytes + mapBytes(fields) + 32;
}

function assertString(value, label, maxBytes = 1500) {
  if (typeof value !== 'string' || utf8.encode(value).byteLength > maxBytes) {
    throw new TypeError(`Invalid snapshot ${label}.`);
  }
}

function assertOnlyKeys(value, allowed, label) {
  const unexpected = Object.keys(value).find((key) => !allowed.includes(key));
  if (unexpected !== undefined) {
    throw new TypeError(`Unexpected field in snapshot ${label}.`);
  }
}

function assertId(value, label) {
  if (typeof value !== 'string' || !ID.test(value)) {
    throw new TypeError(`Invalid snapshot ${label}.`);
  }
}

function assertManifest(manifest, label) {
  if (!manifest || typeof manifest !== 'object' || Array.isArray(manifest)) {
    throw new TypeError(`Invalid snapshot ${label}.`);
  }
  if (manifest.sha256 !== undefined &&
      (typeof manifest.sha256 !== 'string' || !HASH.test(manifest.sha256))) {
    throw new TypeError(`Invalid snapshot ${label} hash.`);
  }
  if (manifest.byteLength !== undefined &&
      (!Number.isSafeInteger(manifest.byteLength) || manifest.byteLength < 0)) {
    throw new TypeError(`Invalid snapshot ${label} byte length.`);
  }
}

function validateAccountCatalogSnapshot(snapshot) {
  if (!snapshot || typeof snapshot !== 'object' || Array.isArray(snapshot) ||
      snapshot.schemaVersion !== SNAPSHOT_SCHEMA_VERSION ||
      !Number.isSafeInteger(snapshot.epoch) || snapshot.epoch < 1 ||
      !Number.isSafeInteger(snapshot.revision) || snapshot.revision < 0 ||
      snapshot.highWater !== snapshot.revision ||
      !Array.isArray(snapshot.folders) ||
      !Array.isArray(snapshot.materials) ||
      !Array.isArray(snapshot.standaloneSubtitles) ||
      !Array.isArray(snapshot.tombstones)) {
    throw new TypeError('Invalid account catalog snapshot envelope.');
  }
  assertOnlyKeys(snapshot, [
    'schemaVersion', 'epoch', 'revision', 'highWater', 'folders',
    'materials', 'standaloneSubtitles', 'tombstones',
  ], 'envelope');

  const materialIds = new Set();
  for (const material of snapshot.materials) {
    assertOnlyKeys(material, [
      'id', 'displayName', 'sourceFileName', 'assetId', 'sha256',
      'byteLength', 'mediaType', 'revision', 'folderIds', 'libraryFields',
      'subtitleTracks', 'learningManifest', 'storagePath',
      'publishedAt', 'publishedAtPrecision', 'sourceChannelId', 'sourceChannelName',
    ], 'material');
    assertId(material.id, 'material ID');
    assertString(material.displayName, 'display name');
    if (material.sourceFileName !== null &&
        material.sourceFileName !== undefined) {
      assertString(material.sourceFileName, 'source file name', 1024);
    }
    if (material.storagePath !== null && material.storagePath !== undefined) {
      assertString(material.storagePath, 'storage path', 1024);
    }
    for (const key of ['publishedAt','publishedAtPrecision','sourceChannelId','sourceChannelName']) {
      if (material[key] != null) assertString(material[key], key, 256);
    }
    assertId(material.assetId, 'asset ID');
    if (typeof material.sha256 !== 'string' || !HASH.test(material.sha256) ||
        !Number.isSafeInteger(material.byteLength) || material.byteLength <= 0 ||
        !['audio/mpeg', 'audio/mp4', 'video/webm'].includes(material.mediaType) ||
        !Number.isSafeInteger(material.revision) || material.revision < 0 ||
        !Array.isArray(material.folderIds) ||
        !Array.isArray(material.subtitleTracks)) {
      throw new TypeError('Invalid account snapshot material.');
    }
    if (materialIds.has(material.id)) {
      throw new TypeError('Duplicate account snapshot material ID.');
    }
    materialIds.add(material.id);
    if (material.libraryFields !== undefined) {
      validateLibraryFields(material.libraryFields, ['materialTitle', 'materialFolders']);
    }
    for (const track of material.subtitleTracks) {
      assertOnlyKeys(track, [
        'languageTag', 'sha256', 'byteLength', 'revision', 'offsetMs',
        'cueProjection',
      ], 'subtitle manifest');
      assertManifest(track, 'subtitle manifest');
    }
    if (material.learningManifest !== null &&
        material.learningManifest !== undefined) {
      assertOnlyKeys(material.learningManifest, [
        'documentId', 'sha256', 'byteLength',
      ], 'learning manifest');
      assertManifest(material.learningManifest, 'learning manifest');
    }
  }

  for (const folder of snapshot.folders) {
    assertOnlyKeys(folder, ['id', 'name', 'parentId', 'libraryFields'], 'folder');
    assertId(folder.id, 'folder ID');
    assertString(folder.name, 'folder name');
    if (folder.parentId !== null) assertId(folder.parentId, 'parent folder ID');
    if (folder.libraryFields !== undefined) {
      validateLibraryFields(folder.libraryFields, ['folderName', 'folderParent']);
    }
  }
  for (const subtitle of snapshot.standaloneSubtitles) {
    assertOnlyKeys(subtitle, [
      'id', 'bindingId', 'relativePath', 'sha256', 'byteLength', 'revision',
      'createdAtMs', 'updatedAtMs',
    ], 'standalone subtitle');
    assertId(subtitle.id, 'standalone subtitle ID');
    assertManifest(subtitle, 'standalone subtitle manifest');
    assertId(subtitle.bindingId, 'standalone subtitle binding ID');
    assertString(subtitle.relativePath, 'standalone subtitle relative path', 2048);
  }
  for (const tombstone of snapshot.tombstones) {
    assertOnlyKeys(tombstone, ['scope', 'id', 'revision'], 'tombstone');
    if (!['materials', 'folders', 'standaloneSubtitles', 'subtitles', 'learning'].includes(tombstone.scope)) {
      throw new TypeError('Invalid account snapshot tombstone scope.');
    }
    assertId(tombstone.id, 'tombstone ID');
    if (!Number.isSafeInteger(tombstone.revision) || tombstone.revision < 0) {
      throw new TypeError('Invalid account snapshot tombstone revision.');
    }
  }

  return snapshot;
}

function validateLibraryFields(fields, allowedFields) {
  if (!fields || typeof fields !== 'object' || Array.isArray(fields)) {
    throw new TypeError('Invalid snapshot LibraryChange revisions.');
  }
  assertOnlyKeys(fields, allowedFields, 'LibraryChange revisions');
  for (const value of Object.values(fields)) {
    if (!value || typeof value !== 'object' || Array.isArray(value)) {
      throw new TypeError('Invalid snapshot LibraryChange revision entry.');
    }
    assertOnlyKeys(value, ['revision', 'opId'], 'LibraryChange revision entry');
    if (!Number.isSafeInteger(value.revision) || value.revision < 0) {
      throw new TypeError('Invalid snapshot LibraryChange revision.');
    }
    assertString(value.opId, 'LibraryChange opId', 128);
  }
}

function assertSnapshotFitsFirestore(pathSegments, snapshot) {
  validateAccountCatalogSnapshot(snapshot);
  const documentBytes = firestoreDocumentSizeBytes(pathSegments, snapshot);
  if (documentBytes > MAX_FIRESTORE_DOCUMENT_BYTES) {
    const error = new RangeError('Account catalog snapshot exceeds Firestore document limit.');
    error.code = 'snapshot_document_too_large';
    error.documentBytes = documentBytes;
    throw error;
  }
  return { documentBytes, safe: documentBytes <= SNAPSHOT_SAFE_BYTES };
}

module.exports = {
  MAX_FIRESTORE_DOCUMENT_BYTES,
  SNAPSHOT_SAFE_BYTES,
  SNAPSHOT_SCHEMA_VERSION,
  assertSnapshotFitsFirestore,
  firestoreDocumentSizeBytes,
  firestoreValueBytes,
  validateAccountCatalogSnapshot,
};

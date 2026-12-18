'use strict';

const { createHash } = require('node:crypto');
const {
  SNAPSHOT_SCHEMA_VERSION,
  assertSnapshotFitsFirestore,
  validateAccountCatalogSnapshot,
} = require('./account-snapshot.cjs');

const OWNER_ID = /^[A-Za-z0-9_-]{1,128}$/;
const FIELDS = Object.freeze({
  folderName: 'folders',
  folderParent: 'folders',
  folderDeleted: 'folders',
  materialTitle: 'materials',
  materialFolders: 'materials',
  materialDeleted: 'materials',
});

function compareVersion(left, right) {
  if (left.revision !== right.revision) return left.revision - right.revision;
  return left.opId.localeCompare(right.opId);
}

function cloneSnapshot(snapshot) {
  return structuredClone(snapshot);
}

function applyCatalogMutation(snapshot, mutation, sequence) {
  if (!Number.isSafeInteger(sequence) || sequence <= snapshot.highWater) {
    throw new RangeError('Catalog sequence must advance the snapshot high-water.');
  }
  const next = cloneSnapshot(snapshot);
  const { scope, id, operation, entity } = mutation;
  if (typeof id !== 'string' || !id || !['upsert', 'delete'].includes(operation)) {
    throw new TypeError('Invalid catalog mutation identity.');
  }

  if (scope === 'materials') {
    const index = next.materials.findIndex((item) => item.id === id);
    if (operation === 'delete') {
      if (index >= 0) next.materials.splice(index, 1);
      addTombstone(next, 'materials', id, sequence);
    } else {
      if (!entity || entity.materialId !== id || entity.status !== 'cloudReady') {
        throw new TypeError('Invalid material catalog source.');
      }
      const previous = index < 0 ? null : next.materials[index];
      const item = {
        id,
        displayName: previous?.libraryFields?.materialTitle ? previous.displayName : entity.title,
        sourceFileName: entity.sourceFileName ?? previous?.sourceFileName ?? null,
        assetId: entity.audioAssetId,
        sha256: entity.assetSha256,
        byteLength: entity.byteLength,
        mediaType: entity.mediaType,
        revision: sequence,
        folderIds: previous?.folderIds ?? [],
        libraryFields: previous?.libraryFields ?? {},
        subtitleTracks: previous?.subtitleTracks ?? [],
        learningManifest: previous?.learningManifest ?? null,
      };
      for (const key of ['publishedAt','publishedAtPrecision','sourceChannelId','sourceChannelName']) {
        const value = entity[key] ?? previous?.[key];
        if (typeof value === 'string' && value.length > 0) item[key] = value;
      }
      const storagePath = entity.storagePath ?? previous?.storagePath;
      if (typeof storagePath === 'string' && storagePath.length > 0) {
        item.storagePath = storagePath;
      }
      if (index < 0) next.materials.push(item);
      else next.materials[index] = item;
      removeTombstone(next, 'materials', id);
    }
  } else if (scope === 'library') {
    applyLibraryChange(next, entity, sequence);
  } else if (scope === 'subtitles') {
    applyChildManifest(next, id, entity, 'subtitleTracks', sequence, operation);
  } else if (scope === 'learning') {
    const materialId = entity?.materialId;
    const material = next.materials.find((item) => item.id === materialId);
    if (material) {
      material.learningManifest = operation === 'delete' ? null : {
        documentId: entity.documentId,
        sha256: entity.sha256,
        byteLength: entity.byteLength,
      };
    }
  } else if (scope === 'standaloneSubtitles') {
    const index = next.standaloneSubtitles.findIndex((item) => item.id === id);
    if (operation === 'delete') {
      if (index >= 0) next.standaloneSubtitles.splice(index, 1);
      addTombstone(next, 'standaloneSubtitles', id, sequence);
    } else {
      if (!entity || entity.fileId !== id) throw new TypeError('Invalid standalone subtitle source.');
      const item = {
        id,
        bindingId: entity.bindingId,
        relativePath: entity.relativePath,
        sha256: entity.sha256,
        byteLength: entity.byteLength,
        revision: entity.revision,
        createdAtMs: entity.createdAtMs,
        updatedAtMs: entity.updatedAtMs,
      };
      if (index < 0) next.standaloneSubtitles.push(item);
      else next.standaloneSubtitles[index] = item;
      removeTombstone(next, 'standaloneSubtitles', id);
    }
  } else {
    throw new TypeError('Unsupported catalog mutation scope.');
  }

  next.revision = sequence;
  next.highWater = sequence;
  validateAccountCatalogSnapshot(next);
  return next;
}

function applyLibraryChange(snapshot, change, sequence) {
  if (!change || !Object.hasOwn(FIELDS, change.field) ||
      typeof change.entityId !== 'string' || !change.entityId ||
      !Number.isSafeInteger(change.revision) || change.revision <= 0 ||
      typeof change.opId !== 'string' || !change.opId) {
    throw new TypeError('Invalid LibraryChange catalog mutation.');
  }
  const collection = FIELDS[change.field];
  const id = change.entityId;
  if (change.field.startsWith('folder')) {
    const index = snapshot.folders.findIndex((folder) => folder.id === id);
    if (change.field === 'folderDeleted') {
      if (index >= 0) snapshot.folders.splice(index, 1);
      addTombstone(snapshot, 'folders', id, sequence);
      return;
    }
    const prior = index < 0 ? { id, name: '', parentId: null, libraryFields: {} } : snapshot.folders[index];
    if (isOlder(change, prior.libraryFields[change.field])) return;
    const folder = { ...prior, libraryFields: { ...prior.libraryFields, [change.field]: { revision: change.revision, opId: change.opId } } };
    if (change.field === 'folderName') folder.name = change.value;
    if (change.field === 'folderParent') folder.parentId = change.value || null;
    if (index < 0) snapshot.folders.push(folder);
    else snapshot.folders[index] = folder;
    removeTombstone(snapshot, 'folders', id);
    return;
  }

  const item = snapshot.materials.find((material) => material.id === id);
  if (!item) {
    if (change.field === 'materialDeleted') addTombstone(snapshot, 'materials', id, sequence);
    return;
  }
  if (isOlder(change, item.libraryFields[change.field])) return;
  if (change.field === 'materialDeleted') {
    snapshot.materials = snapshot.materials.filter((material) => material.id !== id);
    addTombstone(snapshot, 'materials', id, sequence);
    return;
  }
  if (change.field === 'materialTitle') item.displayName = change.value;
  if (change.field === 'materialFolders') {
    const folderIds = JSON.parse(change.value);
    if (!Array.isArray(folderIds) || !folderIds.every((folderId) => typeof folderId === 'string')) {
      throw new TypeError('Invalid material folder placement.');
    }
    item.folderIds = [...new Set(folderIds)].sort();
  }
  item.libraryFields[change.field] = { revision: change.revision, opId: change.opId };
}

function applyChildManifest(snapshot, id, entity, key, sequence, operation) {
  const separator = id.indexOf(':');
  const materialId = entity?.materialId ?? id.slice(0, separator);
  const material = snapshot.materials.find((item) => item.id === materialId);
  if (!material) return;
  if (key === 'subtitleTracks') {
    const languageTag = entity?.languageTag ?? id.slice(separator + 1);
    material.subtitleTracks = material.subtitleTracks.filter((track) => track.languageTag !== languageTag);
    if (operation === 'upsert') {
      material.subtitleTracks.push({
        languageTag,
        sha256: entity.sha256,
        byteLength: entity.byteLength,
        revision: entity.revision,
        offsetMs: entity.offsetMs,
        cueProjection: entity.cueProjection ?? 'original',
      });
      material.subtitleTracks.sort((a, b) => a.languageTag.localeCompare(b.languageTag));
    }
  }
}

function isOlder(change, current) {
  return current && compareVersion(change, current) <= 0;
}

function addTombstone(snapshot, scope, id, revision) {
  const found = snapshot.tombstones.find((entry) => entry.scope === scope && entry.id === id);
  if (found) found.revision = Math.max(found.revision, revision);
  else snapshot.tombstones.push({ scope, id, revision });
}

function removeTombstone(snapshot, scope, id) {
  snapshot.tombstones = snapshot.tombstones.filter((entry) => entry.scope !== scope || entry.id !== id);
}

// Canonical publisher writes these fixed document IDs. Read them inside the
// same transaction as the snapshot so parent/child trigger order is irrelevant.
async function materialHydration(tx, db, uid, materialId, knownSourceRef, knownSourceDoc) {
  const root = 'users/' + uid;
  const materialPath = root + '/materials/' + materialId;
  const specs = [
    ['library', 'materialTitle_' + materialId, root + '/libraryChanges/materialTitle_' + materialId],
    ['library', 'materialFolders_' + materialId, root + '/libraryChanges/materialFolders_' + materialId],
    ['subtitles', materialId + ':en', materialPath + '/subtitleTracks/en'],
    ['subtitles', materialId + ':zh', materialPath + '/subtitleTracks/zh'],
    ['learning', materialId + ':current', materialPath + '/learningDocuments/current'],
    ['library', 'materialDeleted_' + materialId, root + '/libraryChanges/materialDeleted_' + materialId],
  ];
  const docs = await Promise.all(specs.map(([, , path]) =>
    path === knownSourceRef?.path && knownSourceDoc
      ? knownSourceDoc : tx.get(db.doc(path))));
  return specs.flatMap(([scope, id], index) => docs[index].exists
    ? [{ scope, id, operation: 'upsert', entity: docs[index].data() }] : []);
}

function isExactLibraryReplay(snapshot, mutation) {
  const change = mutation.entity;
  if (mutation.scope !== 'library' || mutation.operation !== 'upsert' || !change) return false;
  const { field, entityId, revision, opId, value } = change;
  if (!['folderName', 'folderParent', 'materialTitle', 'materialFolders'].includes(field) ||
      !Number.isSafeInteger(revision) || revision <= 0 || typeof opId !== 'string' ||
      typeof value !== 'string') return false;
  const target = snapshot[FIELDS[field]].find(item => item.id === entityId);
  const version = target?.libraryFields?.[field];
  if (!version || version.revision !== revision || version.opId !== opId) return false;
  if (field === 'folderName') return target.name === value;
  if (field === 'folderParent') return target.parentId === (value || null);
  if (field === 'materialTitle') return target.displayName === value;
  try {
    const ids = JSON.parse(value);
    return Array.isArray(ids) && ids.every(id => typeof id === 'string') &&
      JSON.stringify(target.folderIds) === JSON.stringify([...new Set(ids)].sort());
  } catch {
    return false;
  }
}

function dependentMaterialId(mutation) {
  if (mutation.scope === 'subtitles' || mutation.scope === 'learning') {
    return mutation.entity?.materialId ?? mutation.id.split(':')[0];
  }
  if (mutation.scope === 'library' &&
      ['materialTitle', 'materialFolders'].includes(mutation.entity?.field)) {
    return mutation.entity.entityId;
  }
  return null;
}

function createCatalogProjector({ db, FieldValue }) {
  return async function project(event, mutation, sourceRef) {
    const uid = event.params?.uid;
    if (typeof uid !== 'string' || !OWNER_ID.test(uid) || !event.id) {
      throw new TypeError('Invalid catalog projector event.');
    }
    const receiptId = createHash('sha256').update(event.id).digest('hex');
    const snapshotRef = db.doc(`users/${uid}/snapshots/catalog`);
    const stateRef = db.doc(`users/${uid}/syncV2/state`);
    const receiptRef = db.doc(`users/${uid}/syncV2/catalogReceipts/items/${receiptId}`);
    return db.runTransaction(async (tx) => {
      // A replay needs only the immutable receipt, not the hot account
      // snapshot, sync state or current source document.
      const receipt = await tx.get(receiptRef);
      if (receipt.exists) return receipt.data().sequence;
      const [snapshotDoc, stateDoc, sourceDoc] = await Promise.all([
        tx.get(snapshotRef), tx.get(stateRef),
        ...(sourceRef ? [tx.get(sourceRef)] : []),
      ]);
      if (!snapshotDoc.exists || !stateDoc.exists || stateDoc.data().catalogReady !== true) {
        const error = new Error('Catalog snapshot requires completed backfill.');
        error.code = 'catalog_snapshot_not_ready';
        throw error;
      }
      const current = snapshotDoc.data();
      const state = stateDoc.data();
      if (current.epoch !== state.epoch || current.highWater !== state.catalogRevision) {
        throw new Error('Catalog snapshot and Sync State are inconsistent.');
      }
      const effectiveMutation = sourceRef
        ? {
          ...mutation,
          operation: sourceDoc.exists ? 'upsert' : 'delete',
          entity: sourceDoc.exists ? sourceDoc.data() : mutation.entity,
        }
        : mutation;
      let mutations = [effectiveMutation];
      // Keep the existing V2 journal wire format: one mutation per contiguous
      // sequence, all committed together with snapshot/state/receipt.
      if (sourceRef && effectiveMutation.scope === 'materials' &&
          effectiveMutation.operation === 'upsert' &&
          effectiveMutation.entity.status === 'cloudReady') {
        mutations.push(...await materialHydration(tx, db, uid, effectiveMutation.id));
      } else if (sourceRef && effectiveMutation.operation === 'upsert') {
        const parentId = dependentMaterialId(effectiveMutation);
        if (parentId && !current.materials.some(item => item.id === parentId)) {
          const parent = await tx.get(db.doc('users/' + uid + '/materials/' + parentId));
          if (parent.exists && parent.data().status === 'cloudReady') {
            const hydration = await materialHydration(tx, db, uid, parentId, sourceRef, sourceDoc);
            mutations = [{ scope: 'materials', id: parentId, operation: 'upsert', entity: parent.data() },
              ...hydration.filter(item => item.scope !== effectiveMutation.scope || item.id !== effectiveMutation.id),
              effectiveMutation];
            // Deletion wins over late child triggers; never resurrect a tombstoned material.
            const deletion = mutations.findIndex(item => item.entity?.field === 'materialDeleted');
            if (deletion >= 0) mutations.push(...mutations.splice(deletion, 1));
          }
        }
      }
      // LibraryChange document IDs include the field prefix, but the V2
      // client wire contract uses the actual entity ID (as Explorer does).
      mutations = mutations.map(item => item.scope === 'library'
        ? { ...item, id: item.entity.entityId } : item);
      let sequence = state.catalogRevision;
      let next = current;
      const emitted = [];
      for (const item of mutations) {
        // Only suppress exact, non-deleting library field replays. The
        // snapshot stores these field versions and values losslessly.
        // Other scopes retain their raw payloads and deletion semantics.
        if (isExactLibraryReplay(next, item)) continue;
        next = applyCatalogMutation(next, item, ++sequence);
        emitted.push(item);
      }
      if (emitted.length === 0) {
        tx.create(receiptRef, { sequence, eventId: event.id });
        return sequence;
      }
      const path = ['users', uid, 'snapshots', 'catalog'];
      assertSnapshotFitsFirestore(path, next);
      tx.set(snapshotRef, next);
      tx.set(stateRef, { ...state, catalogRevision: sequence, updatedAt: FieldValue.serverTimestamp() });
      for (const [index, item] of emitted.entries()) {
        const eventSequence = state.catalogRevision + index + 1;
        const eventId = 'e' + String(eventSequence).padStart(16, '0');
        const journalRef = db.doc('users/' + uid + '/syncV2/catalogEvents/items/' + eventId);
        tx.create(journalRef, {
          protocolVersion: 2,
          epoch: current.epoch,
          sequence: eventSequence,
          entityScope: item.scope,
          entityId: item.id,
          operation: item.operation,
          payload: item,
          createdAt: FieldValue.serverTimestamp(),
        });
      }
      tx.create(receiptRef, { sequence, eventId: event.id });
      return sequence;
    }, { maxAttempts: 20 });
  };
}

module.exports = { applyCatalogMutation, createCatalogProjector };

'use strict';

const { validateAccountCatalogSnapshot } = require('./schemas/account-snapshot.cjs');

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

function applyCatalogMutation(snapshot, mutation, sequence) {
  if (!Number.isSafeInteger(sequence) || sequence <= snapshot.highWater) {
    throw new RangeError('Catalog sequence must advance the snapshot high-water.');
  }
  const next = structuredClone(snapshot);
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
      for (const key of ['publishedAt', 'publishedAtPrecision', 'sourceChannelId', 'sourceChannelName']) {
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
    applyChildManifest(next, id, entity, 'subtitleTracks', operation);
  } else if (scope === 'learning') {
    const materialId = entity?.materialId;
    const material = next.materials.find((item) => item.id === materialId);
    if (material) {
      material.learningManifest = operation === 'delete'
        ? null
        : {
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
      if (!entity || entity.fileId !== id) {
        throw new TypeError('Invalid standalone subtitle source.');
      }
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
  if (
    !change ||
    !Object.hasOwn(FIELDS, change.field) ||
    typeof change.entityId !== 'string' ||
    !change.entityId ||
    !Number.isSafeInteger(change.revision) ||
    change.revision <= 0 ||
    typeof change.opId !== 'string' ||
    !change.opId
  ) {
    throw new TypeError('Invalid LibraryChange catalog mutation.');
  }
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
    const folder = {
      ...prior,
      libraryFields: {
        ...prior.libraryFields,
        [change.field]: { revision: change.revision, opId: change.opId },
      },
    };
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

function applyChildManifest(snapshot, id, entity, key, operation) {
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

module.exports = { applyCatalogMutation };

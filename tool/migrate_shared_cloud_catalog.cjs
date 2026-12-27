'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { createRequire } = require('node:module');
const { randomUUID } = require('node:crypto');

const repoRoot = path.resolve(__dirname, '..');
const fnRequire = createRequire(path.join(repoRoot, 'firebase-functions/package.json'));
const { initializeApp, applicationDefault } = fnRequire('firebase-admin/app');
const { getFirestore, FieldValue } = fnRequire('firebase-admin/firestore');
const { getStorage } = fnRequire('firebase-admin/storage');

const { applyCatalogMutation } = require('../firebase-functions/src/sync_v3/catalog-mutation.cjs');
const { validateAccountCatalogSnapshot } = require('../firebase-functions/src/sync_v3/schemas/account-snapshot.cjs');
const { splitCatalogSnapshot, partitionPath } = require('../firebase-functions/src/sync_v3/catalog-partitions.cjs');
const { domainPaths, PLATFORM_OWNER } = require('../firebase-functions/src/sync_v3/domain.cjs');
const { buildSnapshot: buildTaxonomySnapshot } = require('../firebase-functions/src/explorer/category-taxonomy.cjs');

const PROJECT_ID = 'english-learning-player-auth';
const BUCKET_NAME = 'english-learning-player-auth.firebasestorage.app';
const SOURCE_UID = '3S7ARMeYfRQhopFghQKLRUUnbG23';
const PERSONAL_ROOT_FOLDER_NAMES = new Set([
  '中文辯論',
  'Cambridge辯論',
  '青商辯論',
  '青商演講',
]);

function parseArgs(argv) {
  const args = new Set(argv);
  const execute = args.has('--execute');
  const dryRun = args.has('--dry-run') || !execute;
  const forceCounts = args.has('--force-counts');
  return { execute, dryRun, forceCounts };
}

function makeUuidOp(prefix, seed) {
  // Valid v4-like 36-char lowercase hex+hyphen format expected by validateChange/atomicCategoryRecord.
  const { createHash } = require('node:crypto');
  const hex = createHash('sha256').update(`${prefix}:${seed}`).digest('hex');
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-4${hex.slice(13, 16)}-8${hex.slice(17, 20)}-${hex.slice(20, 32)}`;
}

async function listCollectionDocs(colRef) {
  const snap = await colRef.get();
  return snap.docs.map((d) => ({ id: d.id, data: d.data() }));
}

async function commitBatches(db, ops) {
  const CHUNK = 400;
  for (let i = 0; i < ops.length; i += CHUNK) {
    const batch = db.batch();
    for (const op of ops.slice(i, i + CHUNK)) {
      if (op.type === 'set') {
        batch.set(db.doc(op.path), op.data);
      } else if (op.type === 'delete') {
        batch.delete(db.doc(op.path));
      } else {
        throw new Error(`Unsupported batch op: ${op.type}`);
      }
    }
    await batch.commit();
  }
}

function buildSnapshotFromEntities({ uid, generation, revision, materials, folders }) {
  let snapshot = {
    schemaVersion: 1,
    epoch: generation,
    revision: 0,
    highWater: 0,
    folders: [],
    materials: [],
    standaloneSubtitles: [],
    tombstones: [],
  };
  let seq = 0;
  for (const folder of folders) {
    snapshot = applyCatalogMutation(
      snapshot,
      { scope: 'library', id: folder.id, operation: 'upsert', entity: { ...folder.nameChange, ownerId: uid } },
      ++seq,
    );
    if (folder.parentChange) {
      snapshot = applyCatalogMutation(
        snapshot,
        { scope: 'library', id: folder.id, operation: 'upsert', entity: { ...folder.parentChange, ownerId: uid } },
        ++seq,
      );
    }
  }
  for (const item of materials) {
    snapshot = applyCatalogMutation(
      snapshot,
      { scope: 'materials', id: item.id, operation: 'upsert', entity: { ...item.material, ownerId: uid } },
      ++seq,
    );
    if (item.titleChange) {
      snapshot = applyCatalogMutation(
        snapshot,
        { scope: 'library', id: item.id, operation: 'upsert', entity: { ...item.titleChange, ownerId: uid } },
        ++seq,
      );
    }
    if (item.foldersChange) {
      snapshot = applyCatalogMutation(
        snapshot,
        { scope: 'library', id: item.id, operation: 'upsert', entity: { ...item.foldersChange, ownerId: uid } },
        ++seq,
      );
    }
    for (const [lang, track] of Object.entries(item.subtitles)) {
      snapshot = applyCatalogMutation(
        snapshot,
        { scope: 'subtitles', id: `${item.id}:${lang}`, operation: 'upsert', entity: { ...track, ownerId: uid } },
        ++seq,
      );
    }
    if (item.learning) {
      snapshot = applyCatalogMutation(
        snapshot,
        { scope: 'learning', id: `${item.id}:current`, operation: 'upsert', entity: { ...item.learning, ownerId: uid } },
        ++seq,
      );
    }
  }
  snapshot = { ...snapshot, revision, highWater: revision };
  validateAccountCatalogSnapshot(snapshot);
  return snapshot;
}

async function main() {
  const { execute, dryRun, forceCounts } = parseArgs(process.argv.slice(2));
  console.log(JSON.stringify({ mode: execute ? 'EXECUTE' : 'DRY_RUN', projectId: PROJECT_ID, sourceUid: SOURCE_UID }));

  const app = initializeApp({
    credential: applicationDefault(),
    projectId: PROJECT_ID,
    storageBucket: BUCKET_NAME,
  });
  const db = getFirestore(app);
  const bucket = getStorage(app).bucket();
  const userRoot = `users/${SOURCE_UID}`;

  try {
    // 1. Export full read-only snapshot of users/SOURCE_UID for backup BEFORE any check or write.
    const timestamp = new Date().toISOString().replace(/[:.]/g, '-');
    const backupDir = path.resolve(repoRoot, '..', 'elp-migration-backups', timestamp);
    fs.mkdirSync(backupDir, { recursive: true });

    const [
      rawMaterials,
      rawMediaAssets,
      rawIdentities,
      rawLibraryChanges,
      rawPrivateMaterials,
      rawPubGenerations,
      rawSyncV3,
      rawCatalogParts,
    ] = await Promise.all([
      listCollectionDocs(db.collection(`${userRoot}/materials`)),
      listCollectionDocs(db.collection(`${userRoot}/mediaAssets`)),
      listCollectionDocs(db.collection(`${userRoot}/materialIdentities`)),
      listCollectionDocs(db.collection(`${userRoot}/libraryChanges`)),
      listCollectionDocs(db.collection(`${userRoot}/privateMaterials`)),
      listCollectionDocs(db.collection(`${userRoot}/publicationGenerations`)),
      listCollectionDocs(db.collection(`${userRoot}/syncV3`)),
      listCollectionDocs(db.collection(`${userRoot}/syncV3/catalogState/snapshots`)),
    ]);

    const materialsWithChildren = [];
    for (let i = 0; i < rawMaterials.length; i += 25) {
      const chunk = rawMaterials.slice(i, i + 25);
      const enriched = await Promise.all(
        chunk.map(async (m) => {
          const [subs, learns] = await Promise.all([
            listCollectionDocs(db.collection(`${userRoot}/materials/${m.id}/subtitleTracks`)),
            listCollectionDocs(db.collection(`${userRoot}/materials/${m.id}/learningDocuments`)),
          ]);
          return { ...m, subtitleTracks: subs, learningDocuments: learns };
        }),
      );
      materialsWithChildren.push(...enriched);
    }

    const backupPath = path.join(backupDir, 'backup.json');
    fs.writeFileSync(
      backupPath,
      JSON.stringify(
        {
          exportedAt: new Date().toISOString(),
          projectId: PROJECT_ID,
          sourceUid: SOURCE_UID,
          materials: materialsWithChildren,
          mediaAssets: rawMediaAssets,
          materialIdentities: rawIdentities,
          libraryChanges: rawLibraryChanges,
          privateMaterials: rawPrivateMaterials,
          publicationGenerations: rawPubGenerations,
          syncV3: rawSyncV3,
          syncV3CatalogSnapshots: rawCatalogParts,
        },
        null,
        2,
      ),
      'utf8',
    );
    const backupSize = fs.statSync(backupPath).size;
    console.log(JSON.stringify({ event: 'backup_written', backupPath, bytes: backupSize }));

    // 2. Parse libraryChanges & classify folders + materials deterministically.
    const libById = new Map(rawLibraryChanges.map((d) => [d.id, d.data]));
    const folderIds = new Set();
    for (const d of rawLibraryChanges) {
      if (d.data?.field === 'folderName' && typeof d.data.entityId === 'string') {
        folderIds.add(d.data.entityId);
      }
    }

    const activeFolders = new Map();
    const deletedFolderIds = new Set();
    for (const fid of folderIds) {
      const deleted = libById.get(`folderDeleted_${fid}`)?.value === '1';
      if (deleted) {
        deletedFolderIds.add(fid);
        continue;
      }
      const nameChange = libById.get(`folderName_${fid}`);
      const parentChange = libById.get(`folderParent_${fid}`) || null;
      const name = nameChange?.value;
      const parentId = parentChange?.value || null;
      activeFolders.set(fid, { id: fid, name, parentId, nameChange, parentChange });
    }

    function hasPersonalAncestor(fid) {
      const seen = new Set();
      let cur = fid;
      while (cur && !seen.has(cur)) {
        seen.add(cur);
        const f = activeFolders.get(cur);
        if (!f) break;
        if (PERSONAL_ROOT_FOLDER_NAMES.has(f.name)) return true;
        cur = f.parentId;
      }
      return false;
    }

    const personalFolders = [];
    const platformFolders = [];
    const personalFolderIdSet = new Set();
    const platformFolderIdSet = new Set();
    for (const f of activeFolders.values()) {
      if (hasPersonalAncestor(f.id)) {
        personalFolders.push(f);
        personalFolderIdSet.add(f.id);
      } else {
        platformFolders.push(f);
        platformFolderIdSet.add(f.id);
      }
    }

    // Promote top-level personal folders (whose legacy parent was the shared root "英文學習")
    // to independent top-level personal folders so personal and platform catalogs share no folder IDs.
    for (const f of personalFolders) {
      if (f.parentId && platformFolderIdSet.has(f.parentId)) {
        const parentName = activeFolders.get(f.parentId)?.name;
        if (PERSONAL_ROOT_FOLDER_NAMES.has(f.name) && parentName === '英文學習') {
          f.promotedFromPlatformRoot = true;
          f.parentId = null;
          f.parentChange = null;
          continue;
        }
        throw new Error(`Personal folder ${f.id} (${f.name}) has non-personal parent ${f.parentId} (${parentName})`);
      }
    }

    const personalMaterials = [];
    const platformMaterials = [];
    const tombstonedMaterials = [];

    for (const m of materialsWithChildren) {
      if (libById.get(`materialDeleted_${m.id}`)?.value === '1') {
        tombstonedMaterials.push(m);
        continue;
      }
      const titleChange = libById.get(`materialTitle_${m.id}`) || null;
      const foldersChange = libById.get(`materialFolders_${m.id}`) || null;
      let mFolders = [];
      if (foldersChange?.value) {
        try {
          const parsed = JSON.parse(foldersChange.value);
          if (Array.isArray(parsed)) mFolders = parsed;
        } catch {}
      }
      const hasPersonalFolder = mFolders.some((fid) => personalFolderIdSet.has(fid));
      const hasPlatformFolder = mFolders.some((fid) => platformFolderIdSet.has(fid));
      if (hasPersonalFolder && hasPlatformFolder) {
        throw new Error(`Material ${m.id} mixes personal and platform folders: ${JSON.stringify(mFolders)}`);
      }
      const subtitles = {};
      for (const s of m.subtitleTracks) {
        if (['en', 'zh'].includes(s.id)) subtitles[s.id] = s.data;
      }
      const learningDoc = m.learningDocuments.find((l) => l.id === 'current')?.data || null;
      const entry = {
        id: m.id,
        material: m.data,
        subtitles,
        learning: learningDoc,
        titleChange,
        foldersChange,
        folderIds: mFolders,
      };
      if (hasPersonalFolder) {
        personalMaterials.push(entry);
      } else {
        platformMaterials.push(entry);
      }
    }

    const summary = {
      totalMaterialDocs: materialsWithChildren.length,
      liveMaterials: platformMaterials.length + personalMaterials.length,
      tombstonedMaterials: tombstonedMaterials.length,
      platformMaterials: platformMaterials.length,
      personalMaterials: personalMaterials.length,
      platformFolders: platformFolders.map((f) => ({ id: f.id, name: f.name, parentId: f.parentId })),
      personalFolders: personalFolders.map((f) => ({ id: f.id, name: f.name, parentId: f.parentId })),
      privateMaterials: rawPrivateMaterials.length,
      privateMaterialIdsSample: rawPrivateMaterials.slice(0, 5).map((p) => p.id),
    };
    console.log(JSON.stringify({ event: 'classification_summary', summary }, null, 2));

    if (!forceCounts) {
      if (platformMaterials.length + personalMaterials.length !== 381) {
        throw new Error(`Expected 381 live materials, got ${platformMaterials.length + personalMaterials.length}`);
      }
      if (platformMaterials.length !== 355 || personalMaterials.length !== 26) {
        throw new Error(`Expected 355 platform / 26 personal, got ${platformMaterials.length} / ${personalMaterials.length}`);
      }
      if (rawPrivateMaterials.length !== 29) {
        throw new Error(`Expected 29 privateMaterials, got ${rawPrivateMaterials.length}`);
      }
      const platIds = new Set(platformMaterials.map((m) => m.id));
      for (const pm of rawPrivateMaterials) {
        if (!platIds.has(pm.id)) {
          throw new Error(`privateMaterials doc ${pm.id} is NOT in the 355 platform materials!`);
        }
      }
    }

    // 3. Verify EVERY referenced GCS object for the 355 platform materials exists without re-uploading.
    const pathsToCheck = [];
    for (const item of platformMaterials) {
      if (!item.material.storagePath) {
        throw new Error(`Platform material ${item.id} missing storagePath`);
      }
      pathsToCheck.push({ materialId: item.id, kind: 'audio', storagePath: item.material.storagePath, expectedSize: item.material.byteLength });
      for (const [lang, sub] of Object.entries(item.subtitles)) {
        if (!sub.storagePath) throw new Error(`Platform subtitle ${item.id}:${lang} missing storagePath`);
        pathsToCheck.push({ materialId: item.id, kind: `subtitle_${lang}`, storagePath: sub.storagePath, expectedSize: sub.byteLength });
      }
      if (item.learning) {
        if (!item.learning.storagePath) throw new Error(`Platform learning ${item.id} missing storagePath`);
        pathsToCheck.push({ materialId: item.id, kind: 'learning', storagePath: item.learning.storagePath, expectedSize: item.learning.byteLength });
      }
    }
    const missingStorage = [];
    const mismatchedSizes = [];
    for (let i = 0; i < pathsToCheck.length; i += 40) {
      const batch = pathsToCheck.slice(i, i + 40);
      await Promise.all(
        batch.map(async (ref) => {
          const [exists] = await bucket.file(ref.storagePath).exists();
          if (!exists) {
            missingStorage.push(ref);
            return;
          }
          const [meta] = await bucket.file(ref.storagePath).getMetadata();
          if (ref.expectedSize && Number(meta.size) !== Number(ref.expectedSize)) {
            mismatchedSizes.push({ ...ref, actualSize: Number(meta.size) });
          }
        }),
      );
    }
    console.log(
      JSON.stringify({
        event: 'storage_verification',
        checkedObjects: pathsToCheck.length,
        missingCount: missingStorage.length,
        mismatchedSizeCount: mismatchedSizes.length,
      }),
    );
    if (missingStorage.length > 0 || mismatchedSizes.length > 0) {
      console.error({ missingStorage: missingStorage.slice(0, 10), mismatchedSizes: mismatchedSizes.slice(0, 10) });
      throw new Error('Platform GCS verification failed.');
    }

    // 4. Build and validate Platform V3 catalog + categoryTaxonomy + Personal rebuilt V3 catalog + categoryTaxonomy.
    const platformSnapshot = buildSnapshotFromEntities({
      uid: PLATFORM_OWNER,
      generation: 1,
      revision: 1,
      materials: platformMaterials,
      folders: platformFolders,
    });
    const platformPartitions = splitCatalogSnapshot({
      uid: PLATFORM_OWNER,
      snapshot: platformSnapshot,
      generation: 1,
      count: 4,
    });
    const platformTaxonomyChanges = platformFolders.flatMap((f) => {
      const out = [
        {
          ownerId: PLATFORM_OWNER,
          schemaVersion: 1,
          field: 'folderName',
          entityId: f.id,
          value: f.name,
          revision: f.nameChange.revision || 1,
          opId: typeof f.nameChange.opId === 'string' && /^[a-f0-9-]{36}$/i.test(f.nameChange.opId)
            ? f.nameChange.opId.toLowerCase()
            : makeUuidOp('folderName', f.id),
        },
      ];
      if (f.parentChange) {
        out.push({
          ownerId: PLATFORM_OWNER,
          schemaVersion: 1,
          field: 'folderParent',
          entityId: f.id,
          value: f.parentId,
          revision: f.parentChange.revision || 1,
          opId: typeof f.parentChange.opId === 'string' && /^[a-f0-9-]{36}$/i.test(f.parentChange.opId)
            ? f.parentChange.opId.toLowerCase()
            : makeUuidOp('folderParent', f.id),
        });
      }
      return out;
    });
    const platformTaxonomyDoc = buildTaxonomySnapshot(PLATFORM_OWNER, platformTaxonomyChanges, 1);

    const priorCatalogState = rawSyncV3.find((d) => d.id === 'catalogState')?.data;
    const priorTaxDoc = rawSyncV3.find((d) => d.id === 'categoryTaxonomy')?.data;
    const priorGen = priorCatalogState?.generation || 1;
    const nextPersonalGen = priorGen + 1;
    const nextPersonalTaxRev = (priorTaxDoc?.revision || 0) + 1;

    const personalSnapshot = buildSnapshotFromEntities({
      uid: SOURCE_UID,
      generation: nextPersonalGen,
      revision: 0,
      materials: personalMaterials,
      folders: personalFolders,
    });
    const personalPartitions = splitCatalogSnapshot({
      uid: SOURCE_UID,
      snapshot: personalSnapshot,
      generation: nextPersonalGen,
      count: 1,
    });
    const personalTaxonomyChanges = personalFolders.flatMap((f) => {
      const out = [
        {
          ownerId: SOURCE_UID,
          schemaVersion: 1,
          field: 'folderName',
          entityId: f.id,
          value: f.name,
          revision: f.nameChange.revision || 1,
          opId: typeof f.nameChange.opId === 'string' && /^[a-f0-9-]{36}$/i.test(f.nameChange.opId)
            ? f.nameChange.opId.toLowerCase()
            : makeUuidOp('folderName', f.id),
        },
      ];
      if (f.parentChange) {
        out.push({
          ownerId: SOURCE_UID,
          schemaVersion: 1,
          field: 'folderParent',
          entityId: f.id,
          value: f.parentId,
          revision: f.parentChange.revision || 1,
          opId: typeof f.parentChange.opId === 'string' && /^[a-f0-9-]{36}$/i.test(f.parentChange.opId)
            ? f.parentChange.opId.toLowerCase()
            : makeUuidOp('folderParent', f.id),
        });
      }
      return out;
    });
    const personalTaxonomyDoc = buildTaxonomySnapshot(SOURCE_UID, personalTaxonomyChanges, nextPersonalTaxRev);

    const mediaAssetsById = new Map(rawMediaAssets.map((a) => [a.id, a.data]));
    const identitiesBySha = new Map(rawIdentities.map((i) => [i.id, i.data]));
    const pubGenById = new Map(rawPubGenerations.map((g) => [g.id, g.data]));

    const writeOps = [];
    const deleteOps = [];
    const platRoot = 'platformCatalog/v1';

    // Stage platformCatalog/v1 source docs.
    for (const item of platformMaterials) {
      writeOps.push({
        type: 'set',
        path: `${platRoot}/materials/${item.id}`,
        data: { ...item.material, ownerId: PLATFORM_OWNER },
      });
      if (item.material.audioAssetId && mediaAssetsById.has(item.material.audioAssetId)) {
        writeOps.push({
          type: 'set',
          path: `${platRoot}/mediaAssets/${item.material.audioAssetId}`,
          data: { ...mediaAssetsById.get(item.material.audioAssetId), ownerId: PLATFORM_OWNER },
        });
      }
      if (item.material.assetSha256 && identitiesBySha.has(item.material.assetSha256)) {
        const idData = identitiesBySha.get(item.material.assetSha256);
        if (idData.materialId === item.id) {
          writeOps.push({
            type: 'set',
            path: `${platRoot}/materialIdentities/${item.material.assetSha256}`,
            data: { ...idData, ownerId: PLATFORM_OWNER },
          });
          deleteOps.push({ type: 'delete', path: `${userRoot}/materialIdentities/${item.material.assetSha256}` });
        }
      }
      if (pubGenById.has(item.id)) {
        writeOps.push({
          type: 'set',
          path: `${platRoot}/publicationGenerations/${item.id}`,
          data: { ...pubGenById.get(item.id), ownerId: PLATFORM_OWNER },
        });
        deleteOps.push({ type: 'delete', path: `${userRoot}/publicationGenerations/${item.id}` });
      }
      for (const [lang, sub] of Object.entries(item.subtitles)) {
        writeOps.push({
          type: 'set',
          path: `${platRoot}/materials/${item.id}/subtitleTracks/${lang}`,
          data: { ...sub, ownerId: PLATFORM_OWNER },
        });
        deleteOps.push({ type: 'delete', path: `${userRoot}/materials/${item.id}/subtitleTracks/${lang}` });
      }
      if (item.learning) {
        writeOps.push({
          type: 'set',
          path: `${platRoot}/materials/${item.id}/learningDocuments/current`,
          data: { ...item.learning, ownerId: PLATFORM_OWNER },
        });
        deleteOps.push({ type: 'delete', path: `${userRoot}/materials/${item.id}/learningDocuments/current` });
      }
      if (item.titleChange) {
        writeOps.push({
          type: 'set',
          path: `${platRoot}/libraryChanges/materialTitle_${item.id}`,
          data: { ...item.titleChange, ownerId: PLATFORM_OWNER },
        });
        deleteOps.push({ type: 'delete', path: `${userRoot}/libraryChanges/materialTitle_${item.id}` });
      }
      if (item.foldersChange) {
        writeOps.push({
          type: 'set',
          path: `${platRoot}/libraryChanges/materialFolders_${item.id}`,
          data: { ...item.foldersChange, ownerId: PLATFORM_OWNER },
        });
        deleteOps.push({ type: 'delete', path: `${userRoot}/libraryChanges/materialFolders_${item.id}` });
      }
      deleteOps.push({ type: 'delete', path: `${userRoot}/materials/${item.id}` });
    }

    for (const f of platformFolders) {
      writeOps.push({
        type: 'set',
        path: `${platRoot}/libraryChanges/folderName_${f.id}`,
        data: { ...f.nameChange, ownerId: PLATFORM_OWNER },
      });
      deleteOps.push({ type: 'delete', path: `${userRoot}/libraryChanges/folderName_${f.id}` });
      if (f.parentChange) {
        writeOps.push({
          type: 'set',
          path: `${platRoot}/libraryChanges/folderParent_${f.id}`,
          data: { ...f.parentChange, ownerId: PLATFORM_OWNER },
        });
        deleteOps.push({ type: 'delete', path: `${userRoot}/libraryChanges/folderParent_${f.id}` });
      }
    }

    for (const f of personalFolders) {
      if (f.promotedFromPlatformRoot) {
        deleteOps.push({ type: 'delete', path: `${userRoot}/libraryChanges/folderParent_${f.id}` });
      }
    }

    // Delete legacy privateMaterials (all 29 belong to migrated bbc_* platform items).
    for (const pm of rawPrivateMaterials) {
      deleteOps.push({ type: 'delete', path: `${userRoot}/privateMaterials/${pm.id}` });
    }

    // Stage platformCatalog/v1/syncV3 baseline + categoryTaxonomy.
    const platCatalogPaths = domainPaths(PLATFORM_OWNER, 'catalog');
    writeOps.push({
      type: 'set',
      path: platCatalogPaths.manifest,
      data: { protocolVersion: 3, status: 'ACTIVE', migratedAt: FieldValue.serverTimestamp() },
    });
    for (const part of platformPartitions.parts) {
      writeOps.push({
        type: 'set',
        path: partitionPath(PLATFORM_OWNER, 1, part.index, part.partitionCount),
        data: part,
      });
    }
    writeOps.push({
      type: 'set',
      path: platCatalogPaths.state,
      data: {
        protocolVersion: 3,
        domain: 'catalog',
        generation: 1,
        revision: 1,
        retentionFloor: 0,
        snapshotGeneration: 1,
        partitionCount: 4,
        ready: true,
        updatedAt: FieldValue.serverTimestamp(),
      },
    });
    writeOps.push({
      type: 'set',
      path: `${platRoot}/syncV3/categoryTaxonomy`,
      data: platformTaxonomyDoc,
    });

    // Stage personal rebuilt syncV3/catalogState + categoryTaxonomy (leaving progressState & wordBankState untouched).
    const personalCatalogPaths = domainPaths(SOURCE_UID, 'catalog');
    const platformWriteOps = writeOps;
    const personalRebuildOps = [];
    for (const part of personalPartitions.parts) {
      personalRebuildOps.push({
        type: 'set',
        path: partitionPath(SOURCE_UID, nextPersonalGen, part.index, part.partitionCount),
        data: part,
      });
    }
    personalRebuildOps.push({
      type: 'set',
      path: `${userRoot}/syncV3/categoryTaxonomy`,
      data: personalTaxonomyDoc,
    });
    personalRebuildOps.push({
      type: 'set',
      path: personalCatalogPaths.state,
      data: {
        protocolVersion: 3,
        domain: 'catalog',
        generation: nextPersonalGen,
        revision: 0,
        retentionFloor: 0,
        snapshotGeneration: nextPersonalGen,
        partitionCount: 1,
        ready: true,
        updatedAt: FieldValue.serverTimestamp(),
      },
    });

    console.log(
      JSON.stringify({
        event: 'migration_plan_validated',
        platformMaterials: platformSnapshot.materials.length,
        platformFolders: platformSnapshot.folders.length,
        platformPartitions: platformPartitions.parts.length,
        platformBytes: platformPartitions.bytes,
        personalMaterials: personalSnapshot.materials.length,
        personalFolders: personalSnapshot.folders.length,
        personalPartitions: personalPartitions.parts.length,
        personalBytes: personalPartitions.bytes,
        personalGeneration: { from: priorGen, to: nextPersonalGen },
        plannedPlatformWrites: platformWriteOps.length,
        plannedDeletes: deleteOps.length,
        plannedPersonalRebuildWrites: personalRebuildOps.length,
      }),
    );

    if (dryRun) {
      console.log('DRY_RUN complete: 0 Firestore writes/deletes performed.');
      return;
    }

    // Step 1: Write platformCatalog/v1 docs & syncV3 baseline (triggers not deployed yet).
    await commitBatches(db, platformWriteOps);
    // Step 2: Pause personal catalog V3 trigger writes while deleting migrated platform docs.
    await db.doc(personalCatalogPaths.state).update({ ready: false, updatedAt: FieldValue.serverTimestamp() });
    // Step 3: Delete migrated platform docs + 29 privateMaterials from users/SOURCE_UID.
    await commitBatches(db, deleteOps);
    // Step 4: Brief settle & clear any source_failure receipts generated by cleanup triggers.
    await new Promise((r) => setTimeout(r, 5000));
    const failureReceipts = await db
      .collection(`${personalCatalogPaths.state}/receipts`)
      .where('kind', '==', 'source_failure')
      .get();
    if (!failureReceipts.empty) {
      await commitBatches(
        db,
        failureReceipts.docs.map((d) => ({ type: 'delete', path: d.ref.path })),
      );
    }
    // Step 5: Write rebuilt personal snapshot (gen+1, rev 0, 26 materials), taxonomy & ready=true.
    await commitBatches(db, personalRebuildOps);
    console.log(
      JSON.stringify({
        event: 'migration_executed',
        platformWrites: platformWriteOps.length,
        deletes: deleteOps.length,
        clearedReceipts: failureReceipts.size,
        personalRebuildWrites: personalRebuildOps.length,
      }),
    );
  } finally {
    await db.terminate();
  }
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});

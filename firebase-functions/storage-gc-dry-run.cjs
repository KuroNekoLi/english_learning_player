'use strict';

const DEFAULT_MIN_AGE_DAYS = 90;
const RESOURCE_PREFIXES = ['subtitles/', 'learning/'];

async function collectReferences(db, uid) {
  const root = ['users', uid];
  const collections = ['materials', 'mediaAssets', 'standaloneSubtitleFiles'];
  const snapshots = await Promise.all(collections.map((name) =>
    db.collection([...root, name].join('/')).get(),
  ));
  const subcollections = await Promise.all(
    ['subtitleTracks', 'learningDocuments'].map((name) =>
      db.collectionGroup(name).where('ownerId', '==', uid).get(),
    ),
  );
  const refs = new Map();
  for (const snapshot of [...snapshots, ...subcollections]) {
    for (const document of snapshot.docs) {
      const path = document.get('storagePath');
      if (typeof path !== 'string' || path.length === 0) continue;
      const documents = refs.get(path) || [];
      documents.push(document.ref?.path || document.id || 'unknown');
      refs.set(path, documents);
    }
  }
  return refs;
}

async function buildStorageGcDryRun({ db, bucket, uid, nowMs = Date.now(), minAgeDays = DEFAULT_MIN_AGE_DAYS }) {
  if (typeof uid !== 'string' || !/^[A-Za-z0-9_-]{1,128}$/.test(uid)) {
    throw new TypeError('A valid owner UID is required.');
  }
  if (!Number.isSafeInteger(minAgeDays) || minAgeDays < 30 || minAgeDays > 3650) {
    throw new RangeError('Minimum age must be between 30 and 3650 days.');
  }
  const prefix = 'users/' + uid + '/';
  const references = await collectReferences(db, uid);
  const [files] = await bucket.getFiles({ prefix });
  const cutoffMs = nowMs - minAgeDays * 24 * 60 * 60 * 1000;
  const candidates = [];
  for (const file of files) {
    const name = file.name;
    if (!name.startsWith(prefix) ||
        !RESOURCE_PREFIXES.some((part) => name.startsWith(prefix + part))) continue;
    const [metadata] = await file.getMetadata();
    const updatedMs = Date.parse(metadata.updated || '');
    if (!Number.isFinite(updatedMs) || updatedMs > cutoffMs) continue;
    const paths = references.get(name) || [];
    if (paths.length > 0) continue;
    candidates.push({
      path: name,
      generation: String(metadata.generation || ''),
      size: Number(metadata.size || 0),
      updated: metadata.updated,
      sha256: metadata.metadata?.sha256 || null,
      referenceCount: 0,
    });
  }
  return {
    mode: 'dry-run',
    projectId: bucket.projectId || null,
    bucket: bucket.name || null,
    ownerUid: uid,
    minAgeDays,
    scannedObjectCount: files.length,
    candidateCount: candidates.length,
    candidates,
  };
}

async function runCli(argv = process.argv.slice(2), env = process.env) {
  const args = new Map();
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === '--uid' || argv[i] === '--min-age-days') {
      args.set(argv[i], argv[++i]);
    } else {
      throw new Error('Supported options: --uid <ownerUid> --min-age-days <days>');
    }
  }
  const uid = args.get('--uid');
  if (!uid) throw new Error('Missing required --uid <ownerUid>.');
  const minAgeDays = args.has('--min-age-days')
    ? Number(args.get('--min-age-days'))
    : DEFAULT_MIN_AGE_DAYS;
  const { initializeApp, getApps } = require('firebase-admin/app');
  const { getFirestore } = require('firebase-admin/firestore');
  const { getStorage } = require('firebase-admin/storage');
  if (getApps().length === 0) initializeApp({ projectId: env.GC_PROJECT_ID });
  const report = await buildStorageGcDryRun({
    db: getFirestore(),
    bucket: getStorage().bucket(),
    uid,
    minAgeDays,
  });
  process.stdout.write(JSON.stringify(report, null, 2) + '\n');
}

if (require.main === module) {
  runCli().catch((error) => {
    process.stderr.write((error && error.message) || String(error));
    process.stderr.write('\n');
    process.exitCode = 1;
  });
}

module.exports = { buildStorageGcDryRun, collectReferences, runCli, DEFAULT_MIN_AGE_DAYS };

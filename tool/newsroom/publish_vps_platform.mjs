// Promote verified VPS editions into the authenticated shared App feed.
import { createHash } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { join } from 'node:path';
import { createFirebaseServiceAccountTokenProvider } from '/app/dist/coordinator/firebase-service-account.js';

const project = 'english-learning-player-auth';
const bucket = 'english-learning-player-auth.firebasestorage.app';
const prefix = 'platform-newsroom/';
const objectBase = 'https://storage.googleapis.com/storage/v1/b/' + bucket + '/o/';
const uploadBase = 'https://storage.googleapis.com/upload/storage/v1/b/' + bucket + '/o';
const dbRoot = 'projects/' + project + '/databases/(default)/documents';
const api = 'https://firestore.googleapis.com/v1/' + dbRoot;
const catalog = 'platformCatalog/v1';
const pointer = catalog + '/newsroom/current';
const digestPattern = /^[a-f0-9]{64}$/;
const tokenFor = createFirebaseServiceAccountTokenProvider({
  credentialFile: '/run/secrets/firebase_service_account',
  expectedProject: project,
  fetcher: (url, opts) => fetch(url, { ...opts, redirect: 'error', signal: AbortSignal.timeout(18000) }),
});
const now = Date.now();
const offset = 8 * 3600000;
const day = 86400000;
const cutoff = Math.floor((now + offset) / day) * day - offset - 2 * day;

function hex(bytes) {
  return createHash('sha256').update(bytes).digest('hex');
}

async function request(url, options = {}) {
  const { method = 'GET', body, type, allowed = [] } = options;
  const headers = { authorization: 'Bearer ' + await tokenFor() };
  if (type) headers['content-type'] = type;
  const res = await fetch(url, {
    method, headers, body, redirect: 'error', signal: AbortSignal.timeout(25000),
  });
  if (!res.ok && !allowed.includes(res.status)) {
    throw new Error(method + ' ' + new URL(url).hostname + ' returned HTTP ' + res.status);
  }
  return res;
}

function valid(row) {
  return row && /^[A-Za-z0-9_-]{1,128}$/.test(row.materialId || '') &&
    /^[a-f0-9]{20}$/.test(row.editionId || '') && Number.isSafeInteger(row.id) &&
    row.id > 0 && row.sound === true && Number.isInteger(row.clipCount) &&
    row.clipCount > 0 && row.clipCount <= 10000 && typeof row.srt === 'string' &&
    digestPattern.test(row.audioSha256 || '') && digestPattern.test(row.subtitleSha256 || '') &&
    Date.parse(row.issuedAt) > 0 && Date.parse(row.issuedAt) <= now;
}

async function readDocument(path) {
  const res = await request(api + '/' + path, { allowed: [404] });
  return res.status === 404 ? null : res.json();
}

async function live(row) {
  const base = catalog + '/materials/' + row.materialId;
  const [material, deleted, subtitle] = await Promise.all([
    readDocument(base),
    readDocument(catalog + '/libraryChanges/materialDeleted_' + row.materialId),
    readDocument(base + '/subtitleTracks/en'),
  ]);
  const m = material?.fields, t = subtitle?.fields;
  return !deleted && m?.ownerId?.stringValue === 'platform' &&
    m?.materialId?.stringValue === row.materialId && m.status?.stringValue === 'cloudReady' &&
    m.assetSha256?.stringValue === row.audioSha256 &&
    t?.ownerId?.stringValue === 'platform' && t.materialId?.stringValue === row.materialId &&
    t.sha256?.stringValue === row.subtitleSha256;
}

async function current() {
  const doc = await readDocument(pointer);
  if (!doc) return { rows: [], guard: { exists: false }, digest: '' };
  const digest = doc.fields?.indexSha256?.stringValue;
  if (!digestPattern.test(digest || '') || !doc.updateTime) {
    throw new Error('Existing shared edition pointer is invalid');
  }
  const response = await request(objectBase + encodeURIComponent(prefix + 'indexes/' + digest + '.json') + '?alt=media');
  const bytes = Buffer.from(await response.arrayBuffer());
  if (bytes.length > 4 * 1024 * 1024 || hex(bytes) !== digest) {
    throw new Error('Existing shared edition index failed integrity verification');
  }
  const rows = JSON.parse(bytes);
  if (!Array.isArray(rows) || rows.length > 60) throw new Error('Existing edition rows invalid');
  const archive = JSON.parse(doc.fields.archiveJson?.stringValue || '{}');
  return { rows, guard: { updateTime: doc.updateTime }, digest, archive };
}

async function upload(name, bytes, type) {
  const hash = createHash('md5').update(bytes).digest('base64');
  const existing = async (objectName) => {
    const response = await request(objectBase + encodeURIComponent(objectName), { allowed: [404] });
    return response.status === 404 ? null : response.json();
  };

  // Reuse the same verified bytes already uploaded in private Debug when present.
  // In particular, this avoids a second upload of the migrated 17-material issue.
  if (name.startsWith(prefix + 'edition/')) {
    const debugName = 'debug-editions/active/' + name.slice(prefix.length);
    const debug = await existing(debugName);
    if (debug?.md5Hash === hash) {
      const copied = await request(objectBase + encodeURIComponent(debugName) + '/copyTo/b/' +
        bucket + '/o/' + encodeURIComponent(name) + '?ifGenerationMatch=0', {
          method: 'POST', allowed: [403, 412],
        });
      if (copied.ok) return;
      if (copied.status === 412 && (await existing(name))?.md5Hash === hash) return;
    }
  }
  const url = uploadBase + '?' + new URLSearchParams({ name, ifGenerationMatch: '0', uploadType: 'media' });
  const written = await request(url, { method: 'POST', body: bytes, type, allowed: [412] });
  if (written.status === 412 && (await existing(name))?.md5Hash !== hash) {
    throw new Error('Existing shared object is different from the verified bundle');
  }
}

async function main() {
  if (process.argv[2] !== '/bundle' || process.argv.length !== 3) {
    throw new Error('Use the mounted, verified bundle');
  }
  const incoming = JSON.parse(await readFile('/bundle/current.json', 'utf8'));
  if (!Array.isArray(incoming) || incoming.length > 60) throw new Error('Invalid verified bundle');
  const prior = await current();
  const merged = new Map();
  for (const row of [...prior.rows, ...incoming]) if (valid(row)) merged.set(row.materialId, row);
  const rows = [];
  const todo = [...merged.values()];
  for (let i = 0; i < todo.length; i += 4) {
    const chunk = todo.slice(i, i+4);
    const admitted = await Promise.all(chunk.map(live));
    rows.push(...chunk.filter((_, n) => admitted[n]));
  }
  rows.sort((a, b) => Date.parse(b.issuedAt) - Date.parse(a.issuedAt));
  const counts = new Map();
  for (const r of rows) if (r.pair) counts.set(r.editionId, (counts.get(r.editionId) || 0) + 1);
  for (const r of rows) if (counts.get(r.editionId) !== 2) Object.assign(r, { pair: '', compare: '', intro: '' });
  if (rows.length > 60) throw new Error('Too many recent entries for the shared index');
  // Keep the fast feed bounded. Older issues remain directly addressable
  // by Taipei day, behind exactly the same live source and account checks.
  const archive = { ...prior.archive };
  const history = new Map();
  for (const row of rows) {
    if (Date.parse(row.issuedAt) >= cutoff) continue;
    const date = new Date(Date.parse(row.issuedAt) + offset).toISOString().slice(0, 10);
    if (!history.has(date)) history.set(date, []);
    history.get(date).push(row);
  }
  const active = rows.filter(r => Date.parse(r.issuedAt) >= cutoff);
  const bytes = Buffer.from(JSON.stringify(active));
  if (bytes.length > 4 * 1024 * 1024) throw new Error('Shared index is oversized');
  const digest = hex(bytes);
  if ((!history.size && digest === prior.digest) || (!prior.digest && !rows.length)) {
    console.log('Shared issue unchanged', rows.length);
    return;
  }
  console.log('Verified active shared materials', rows.length);
  const priorMedia = new Set(prior.rows.map(row => row.editionId + '/' + row.id));
  for (const row of rows) {
    if (priorMedia.has(row.editionId + '/' + row.id)) continue;
    const files = Array.from({ length: row.clipCount }, (_, i) => [row.id + '-' + i + '.wav', 'audio/wav']);
    for (const extension of ['png','jpg','jpeg','webp']) {
      if (row.cover === 'edition/' + row.id + '.' + extension) {
        files.push([row.id + '.' + extension, extension === 'jpg' ? 'image/jpeg' : 'image/' + extension]);
      }
    }
    for (let start = 0; start < files.length; start += 8) {
      await Promise.all(files.slice(start, start+8).map(async ([file, type]) => {
        const location = 'edition/' + row.editionId + '/' + file;
        const data = await readFile(join('/bundle', location));
        if (!data.length || data.length > 10 * 1024 * 1024) throw new Error('Invalid shared media size');
        await upload(prefix + location, data, type);
      }));
    }
    console.log('Verified immutable shared media', row.editionId, row.id, files.length);
  }
  for (const [date, group] of history) {
    const contents = Buffer.from(JSON.stringify(group));
    if (contents.length > 4 * 1024 * 1024) throw new Error('Archive day too large');
    archive[date] = hex(contents);
    await upload(prefix + 'indexes/' + archive[date] + '.json', contents, 'application/json');
  }
  await upload(prefix + 'indexes/' + digest + '.json', bytes, 'application/json');
  const outcome = await request(api + ':commit', {
    method: 'POST', type: 'application/json',
    body: JSON.stringify({ writes: [{
      update: { name: dbRoot + '/' + pointer, fields: {
        schemaVersion: { integerValue: '1' }, indexSha256: { stringValue: digest },
        activeCount: { integerValue: String(active.length) },
        archiveJson: { stringValue: JSON.stringify(archive) },
      } }, currentDocument: prior.guard,
      updateTransforms: [{ fieldPath: 'publishedAt', setToServerValue: 'REQUEST_TIME' }],
    }] }),
  });
  if (!outcome.ok) throw new Error('Shared pointer did not switch');
  console.log('Published authenticated shared issue', rows.length, digest);
}

main().catch(error => {
  console.error(error.message);
  process.exitCode = 1;
});

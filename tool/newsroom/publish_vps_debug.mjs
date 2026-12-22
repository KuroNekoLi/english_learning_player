// Publish only the shared catalog's verified candidates, to the existing private Debug site.
import { readFile, readdir, stat } from 'node:fs/promises';
import { createHash } from 'node:crypto';
import { join } from 'node:path';
import { createFirebaseServiceAccountTokenProvider } from '/app/dist/coordinator/firebase-service-account.js';

const project = 'english-learning-player-auth';
const bucket = 'english-learning-player-auth.firebasestorage.app';
const prefix = 'debug-editions/active/';
const storage = `https://storage.googleapis.com/storage/v1/b/${bucket}/o/`;
const upload = `https://storage.googleapis.com/upload/storage/v1/b/${bucket}/o`;
const currentName = prefix + 'current.json';
const catalog = `https://firestore.googleapis.com/v1/projects/${project}/databases/(default)/documents/platformCatalog/v1`;
const idPattern = /^[A-Za-z0-9_-]{1,128}$/;
const revisionPattern = /^[a-f0-9]{20}$/;
const shaPattern = /^[a-f0-9]{64}$/;
const tokenFor = createFirebaseServiceAccountTokenProvider({
  credentialFile: '/run/secrets/firebase_service_account',
  expectedProject: project,
  fetcher: (url, options) => fetch(url, { ...options, redirect: 'error', signal: AbortSignal.timeout(18000) }),
});
const TIMEZONE_OFFSET = 8 * 60 * 60 * 1000;
const DAY = 24 * 60 * 60 * 1000;
const firstDay = Math.floor((Date.now() + TIMEZONE_OFFSET) / DAY) * DAY - 13 * DAY;

async function request(url, { method = 'GET', body, type, allowed = [] } = {}) {
  const headers = { authorization: `Bearer ${await tokenFor()}` };
  if (type) headers['content-type'] = type;
  const result = await fetch(url, { method, headers, body, redirect: 'error',
    signal: AbortSignal.timeout(25000) });
  if (!result.ok && !allowed.includes(result.status)) {
    throw new Error(`Debug storage operation failed, HTTP ${result.status}`);
  }
  return result;
}

function validRow(row) {
  const issuedAt = Date.parse(row.issuedAt);
  return idPattern.test(row.materialId || '') &&
    revisionPattern.test(row.editionId || '') && shaPattern.test(row.audioSha256 || '') &&
    Number.isSafeInteger(row.id) && row.id > 0 && issuedAt <= Date.now() &&
    issuedAt + TIMEZONE_OFFSET >= firstDay && Boolean(row.recording);
}

async function stillShared(row) {
  const path = `${catalog}/materials/${row.materialId}`;
  const [track, material, tombstone] = await Promise.all([
    request(path + '/subtitleTracks/en', { allowed: [404] }),
    request(path, { allowed: [404] }),
    request(`${catalog}/libraryChanges/materialDeleted_${row.materialId}`, { allowed: [404] }),
  ]);
  if (material.status !== 200 || tombstone.status !== 404 || track.status !== 200) return false;
  const subtitle = (await track.json()).fields;
  if (subtitle?.ownerId?.stringValue !== 'platform' ||
      subtitle.materialId?.stringValue !== row.materialId ||
      subtitle.sha256?.stringValue !== row.subtitleSha256) return false;
  const { fields } = await material.json();
  return fields?.ownerId?.stringValue === 'platform' &&
         fields?.materialId?.stringValue === row.materialId &&
         fields?.status?.stringValue === 'cloudReady' &&
         fields?.assetSha256?.stringValue === row.audioSha256;
}

const pointer = catalog + '/newsroom/debug';
async function current() {
  const ref = await request(pointer, { allowed: [404] });
  if (ref.ok) {
    const doc = await ref.json();
    const digest = doc.fields?.indexSha256?.stringValue;
    if (!shaPattern.test(digest || '') || !doc.updateTime) throw new Error('Invalid Debug pointer');
    const file = await request(storage + encodeURIComponent(prefix + 'indexes/' + digest + '.json') + '?alt=media');
    const bytes = Buffer.from(await file.arrayBuffer());
    if (bytes.length > 4194304 || createHash('sha256').update(bytes).digest('hex') !== digest) throw new Error('Invalid Debug index');
    const rows = JSON.parse(bytes);
    if (!Array.isArray(rows) || rows.length > 60) throw new Error('Invalid Debug entries');
    return { rows, updateTime: doc.updateTime };
  }
  const meta = await request(storage + encodeURIComponent(currentName), { allowed: [404] });
  if (meta.status === 404) return { generation: '0', rows: [] };
  const { generation } = await meta.json();
  if (!/^\d+$/.test(generation || '')) throw new Error('Debug index generation is invalid');
  const data = await request(storage + encodeURIComponent(currentName) + '?alt=media&generation=' + generation);
  const rows = await data.json();
  if (!Array.isArray(rows) || rows.length > 120) throw new Error('Debug index is invalid');
  return { generation, rows };
}

async function send(name, generation, body, type) {
  const url = upload + '?' + new URLSearchParams({ name, ifGenerationMatch: generation, uploadType: 'media' });
  return request(url, { method: 'POST', body, type, allowed: [412] });
}

async function main() {
  const root = process.argv[2];
  if (root !== '/bundle') throw new Error('Use the mounted verified bundle');
  const local = JSON.parse(await readFile(join(root, 'current.json'), 'utf8'));
  const config = await request(storage + encodeURIComponent('debug-editions/config.json') + '?alt=media');
  const access = await config.json();
  if (access.enabled !== true || !(Date.parse(access.expiresAt) > Date.now())) {
    throw new Error('The protected Debug access window has expired');
  }
  const active = await current();
  const merged = new Map();
  // Keep unexpired exercises from a prior backfill. New publications append.
  const candidates = [...active.rows, ...local];
  for (const row of candidates) {
    if (validRow(row)) merged.set(row.materialId, row);
  }
  const rows = [];
  const unique = [...merged.values()];
  for (let start = 0; start < unique.length; start += 4) {
    const window = unique.slice(start, start+4);
    const live = await Promise.all(window.map(stillShared));
    rows.push(...window.filter((_, index) => live[index]));
  }
  console.log('Validated shared permissions for', rows.length, 'of', unique.length, 'materials');
  rows.sort((a,b) => Date.parse(b.issuedAt)-Date.parse(a.issuedAt));
  rows.splice(60);
  while (rows.length && Buffer.byteLength(JSON.stringify(rows))>4*1024*1024) rows.pop();
  const counts = new Map();
  for (const row of rows) if (row.pair) counts.set(row.editionId, (counts.get(row.editionId) || 0) + 1);
  for (const row of rows) if (counts.get(row.editionId) !== 2) {
    Object.assign(row, { pair: '', compare: '', intro: '' });
  }
  const bytes = JSON.stringify(rows);
  if (active.updateTime && bytes === JSON.stringify(active.rows)) {
    console.log('Debug issue unchanged');
    return;
  }
  const priorVersions = new Set(active.rows.filter(validRow).map(r => r.editionId));
  const versions = new Set(rows.map(r => r.editionId));
  for (const edition of versions) {
    if (priorVersions.has(edition)) continue;
    const directory = join(root, 'edition', edition);
    const names = await readdir(directory);
    if (!names.length || names.length > 10000) throw new Error('Invalid edition media count');
    console.log('Uploading immutable media', edition, names.length);
    for (let start = 0; start < names.length; start += 12) {
      await Promise.all(names.slice(start, start+12).map(async name => {
        if (!/^\d+(?:-\d+\.wav|-[a-f0-9]{16}\.m4a|\.(?:png|jpe?g|webp))$/.test(name)) {
          throw new Error('Unexpected edition media name');
        }
        const path = join(directory, name);
        const info = await stat(path);
        if (!info.isFile() || info.size < 1 || info.size > 10 * 1024 * 1024) {
          throw new Error('Edition media exceeds per-object limit');
        }
        const extension = name.split('.').at(-1);
        const type = extension === 'wav' ? 'audio/wav' : extension === 'm4a' ? 'audio/mp4' :
          extension.startsWith('jp') ? 'image/jpeg' : `image/${extension}`;
        const object = prefix + `edition/${edition}/${name}`;
        const data = await readFile(path);
        const stored = await send(object, '0', data, type);
        if (stored.status === 412) {
          const remote = await request(storage + encodeURIComponent(object));
          const metadata = await remote.json();
          if (metadata.md5Hash !== createHash('md5').update(data).digest('base64')) {
            throw new Error('Existing Debug media differs from the verified candidate');
          }
        }
      }));
    }
  }
  const digest = createHash('sha256').update(bytes).digest('hex');
  const object = prefix + 'indexes/' + digest + '.json';
  const written = await send(object, '0', bytes, 'application/json; charset=utf-8');
  if (!written.ok) {
    const data = await request(storage + encodeURIComponent(object) + '?alt=media');
    if (await data.text() !== bytes) throw new Error('Debug index integrity failed');
  }
  const guard = active.updateTime ? 'currentDocument.updateTime=' + encodeURIComponent(active.updateTime) : 'currentDocument.exists=false';
  await request(pointer + '?' + guard, { method: 'PATCH', type: 'application/json',
    body: JSON.stringify({ fields: { indexSha256: { stringValue: digest } } }) });
  console.log('Private Debug issue updated', rows.length, digest);
}

main().catch(error => {
  console.error(error.message);
  process.exitCode = 1;
});

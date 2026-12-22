'use strict';

const { HttpsError } = require('firebase-functions/v2/https');
const { createHash } = require('node:crypto');

const root = 'platformCatalog/v1';
const prefix = 'platform-newsroom';
const pointer = root + '/newsroom/current';
const id = /^[A-Za-z0-9_-]{1,128}$/;
const revision = /^[a-f0-9]{20}$/;
const sha = /^[a-f0-9]{64}$/;
const day = 86400000;
const offset = 8 * 3600000;
const maxIndexBytes = 4 * 1024 * 1024;

function recent(value, now) {
  const issued = Date.parse(value);
  const cutoff = Math.floor((now + offset) / day) * day - offset - 2 * day;
  return issued >= cutoff && issued <= now;
}

function validRow(item) {
  return item && typeof item === 'object' && id.test(item.materialId || '') &&
    revision.test(item.editionId || '') && sha.test(item.audioSha256 || '') &&
    sha.test(item.subtitleSha256 || '') && Number.isSafeInteger(item.id) &&
    item.id > 0 && item.sound === true && typeof item.srt === 'string' &&
    Number.isInteger(item.clipCount) && item.clipCount > 0 && item.clipCount <= 10000;
}

function mediaName(row, file) {
  return prefix + '/edition/' + row.editionId + '/' + file;
}

function sourceRefs(db, row) {
  const material = root + '/materials/' + row.materialId;
  return [db.doc(material), db.doc(root + '/libraryChanges/materialDeleted_' + row.materialId),
    db.doc(material + '/subtitleTracks/en')];
}

function authorized(row, [doc, tombstone, track]) {
  const material = doc.data(), subtitle = track.data();
  return Boolean(!tombstone.exists && material?.ownerId === 'platform' &&
    material?.materialId === row.materialId && material.status === 'cloudReady' &&
    material.assetSha256 === row.audioSha256 && subtitle?.ownerId === 'platform' &&
    subtitle.materialId === row.materialId && subtitle.sha256 === row.subtitleSha256);
}

function createSharedNewsroom({ db, bucket, clock = Date.now }) {
  let cachedIndex;

  async function loadIndex(date) {
    const current = (await db.doc(pointer).get()).data();
    if (!current) return { rows: [], days: [] };
    if (current.schemaVersion !== 1 || !sha.test(current.indexSha256 || '')) {
      throw new HttpsError('failed-precondition', 'Invalid edition pointer.');
    }
    const archive = JSON.parse(current.archiveJson || '{}');
    const days = Object.keys(archive).filter(k => /^\d{4}-\d\d-\d\d$/.test(k) && sha.test(archive[k]));
    if (date && !days.includes(date)) throw new HttpsError('not-found', 'Issue unavailable.');
    const digest = date ? archive[date] : current.indexSha256;
    if (cachedIndex?.digest === digest) return { rows: cachedIndex.rows, days };
    const file = bucket.file(prefix + '/indexes/' + digest + '.json');
    const [metadata] = await file.getMetadata();
    if (!Number.isSafeInteger(Number(metadata.size)) || Number(metadata.size) > maxIndexBytes) {
      throw new HttpsError('failed-precondition', 'Edition index too large.');
    }
    const [bytes] = await file.download();
    if (bytes.length > maxIndexBytes || createHash('sha256').update(bytes).digest('hex') !== digest) {
      throw new HttpsError('failed-precondition', 'Edition index integrity failed.');
    }
    const rows = JSON.parse(bytes.toString('utf8'));
    if (!Array.isArray(rows) || rows.length > 60 || !rows.every(validRow) ||
        new Set(rows.map(row => row.materialId)).size !== rows.length) {
      throw new HttpsError('failed-precondition', 'Invalid edition rows.');
    }
    cachedIndex = { digest, rows };
    return { rows, days };
  }

  async function signed(path, now) {
    const [url] = await bucket.file(path).getSignedUrl({
      version: 'v4', action: 'read', expires: now + 10 * 60 * 1000,
    });
    return url;
  }

  return async (request) => {
    if (!request.auth?.uid) throw new HttpsError('unauthenticated', 'Sign in to open shared editions.');
    const data = request.data;
    if (!data || typeof data !== 'object' || Array.isArray(data)) {
      throw new HttpsError('invalid-argument', 'Select an edition operation.');
    }
    const now = clock();
    const date = data.date;
    const archived = typeof date === 'string' && /^\d{4}-\d\d-\d\d$/.test(date);
    const keys = Object.keys(data).length;
    const inScope = row => archived
      ? Date.parse(row.issuedAt) <= now &&
        new Date(Date.parse(row.issuedAt) + offset).toISOString().slice(0, 10) === date
      : recent(row.issuedAt, now);
    if (data.action === 'index' && (keys === 1 || (keys === 2 && archived))) {
      const issue = await loadIndex(date);
      const rows = issue.rows.filter(inScope);
      const extra = !archived && issue.days.length ? { archiveDays: issue.days.sort().reverse() } : {};
      if (!rows.length) return { ...extra, rows: [] };
      const snapshots = await db.getAll(...rows.flatMap(row => sourceRefs(db, row)));
      const visible = rows.filter((row, i) => authorized(row, snapshots.slice(i * 3, i * 3 + 3)));
      const counts = new Map();
      for (const row of visible) {
        if (row.pair) counts.set(row.editionId, (counts.get(row.editionId) || 0) + 1);
      }
      return { ...extra, rows: await Promise.all(visible.map(async row => {
        const copy = { ...row, pair: '', compare: '', intro: '', cover: '' };
        if (counts.get(row.editionId) === 2) {
          Object.assign(copy, { pair: row.pair, compare: row.compare, intro: row.intro });
        }
        if (['png','jpg','jpeg','webp'].some(ext => row.cover === 'edition/' + row.id + '.' + ext)) {
          copy.cloudCover = await signed(mediaName(row, row.cover.split('/').at(-1)), now);
        }
        return copy;
      })) };
    }
    if (data.action === 'clip' && (keys === 4 || (keys === 5 && archived)) &&
        id.test(data.materialId || '') && revision.test(data.editionId || '') &&
        Number.isInteger(data.cue) && data.cue >= 0) {
      const row = (await loadIndex(date)).rows.find(r => r.materialId === data.materialId &&
        r.editionId === data.editionId && inScope(r) && data.cue < r.clipCount);
      if (!row || !authorized(row, await db.getAll(...sourceRefs(db, row)))) {
        throw new HttpsError('not-found', 'This recording is unavailable.');
      }
      return { url: await signed(mediaName(row, row.id + '-' + data.cue + '.wav'), now) };
    }
    throw new HttpsError('invalid-argument', 'Unknown edition operation.');
  };
}

module.exports = { createSharedNewsroom, recent };

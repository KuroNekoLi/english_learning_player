'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { createHash } = require('node:crypto');
const { createSharedNewsroom } = require('../../firebase-functions/shared-newsroom.cjs');

const now = Date.parse('2026-12-20T11:30:00Z');
const media = 'a'.repeat(64), subtitle = 'b'.repeat(64);
const revision = '1'.repeat(20);
const issue = {
  id: 800, materialId: 'bbc_verified', editionId: revision, issuedAt: '2026-12-18T00:00:00+08:00',
  audioSha256: media, subtitleSha256: subtitle, clipCount: 2, sound: true,
  srt: 'aligned', feature: null, cover: 'edition/800.jpg', pair: 'A', compare: 'incomplete',
};
const old = { ...issue, id: 801, materialId: 'old', issuedAt: '2026-12-17T23:59:59+08:00' };
const auth = { uid: 'reader' };

function fixture(historical = false) {
  const json = Buffer.from(JSON.stringify([issue, old]));
  const digest = createHash('sha256').update(json).digest('hex');
  const signed = [];
  let deleted = false, mismatch = false, tampered = false;
  const doc = path => ({ path, get: async () => ({
    data: () => ({ schemaVersion: 1, indexSha256: digest, archiveJson: historical ? JSON.stringify({"2026-12-17":digest}) : undefined }),
  }) });
  const db = {
    doc,
    getAll: async (...refs) => refs.map(({ path }) => {
      if (path.includes('/libraryChanges/')) return { exists: deleted, data: () => null };
      const base = { ownerId: 'platform', materialId: path.includes('/materials/old') ? old.materialId : issue.materialId };
      return { exists: true, data: () => path.endsWith('/en') ?
        { ...base, sha256: mismatch ? 'c'.repeat(64) : subtitle } :
        { ...base, status: 'cloudReady', assetSha256: media } };
    }),
  };
  const bucket = { file: path => ({
    getMetadata: async () => [{ size: String(json.length) }],
    download: async () => [tampered ? Buffer.from('[]') : json],
    getSignedUrl: async (options) => {
      signed.push([path, options.expires]);
      return ['https://storage.googleapis.com/example/' + path];
    },
  }) };
  return {
    signed, run: createSharedNewsroom({ db, bucket, clock: () => now }),
    delete: () => { deleted = true; },
    mismatch: () => { mismatch = true; },
    tamper: () => { tampered = true; },
  };
}

test('auth, Taipei retention and paired article integrity', async () => {
  const f = fixture();
  await assert.rejects(f.run({ data: { action: 'index' } }), { code: 'unauthenticated' });
  const result = await f.run({ auth, data: { action: 'index' } });
  assert.equal(result.rows.length, 1);
  assert.equal(result.rows[0].materialId, issue.materialId);
  assert.equal(result.rows[0].pair, '');
  assert.equal(result.rows[0].feature, null);
  assert.deepEqual(f.signed, [['platform-newsroom/edition/' + revision + '/800.jpg', now + 600000]]);
});

test('clips require the current live tuple and an authorized cue', async () => {
  const f = fixture(), data = { action: 'clip', materialId: issue.materialId, editionId: revision, cue: 1 };
  const result = await f.run({ auth, data });
  assert.match(result.url, /800-1\.wav$/);
  await assert.rejects(f.run({ auth, data: { ...data, cue: 2 } }), { code: 'not-found' });
  await assert.rejects(f.run({ auth, data: { ...data, path: 'other' } }), { code: 'invalid-argument' });
  f.delete();
  await assert.rejects(f.run({ auth, data }), { code: 'not-found' });
  assert.deepEqual(await f.run({ auth, data: { action: 'index' } }), { rows: [] });
});

test('changed subtitle version or corrupted index cannot serve a stale lesson', async () => {
  const f = fixture();
  f.mismatch();
  assert.deepEqual(await f.run({ auth, data: { action: 'index' } }), { rows: [] });
  const g = fixture();
  g.tamper();
  await assert.rejects(g.run({ auth, data: { action: 'index' } }), { code: 'failed-precondition' });
});

test('archive uses pinned Taipei date and rechecks live material for every clip', async () => {
  const f = fixture(true);
  const days = (await f.run({ auth, data: { action: 'index' } })).archiveDays;
  assert.deepEqual(days,['2026-12-17']);
  const date = days[0];
  const result = await f.run({auth, data: { action: 'index', date }});
  assert.deepEqual(result.rows.map(r => r.materialId), ['old']);
  const data = { action: 'clip', date, materialId: 'old', editionId: revision, cue: 0 };
  assert.match((await f.run({auth,data})).url,/801-0[.]wav$/);
  await assert.rejects(f.run({auth,data:{...data,date:'2026-12-16'}}),{code:'not-found'});
  await assert.rejects(f.run({auth,data:{...data,date:'../old'}}),{code:'invalid-argument'});
  f.delete();
  await assert.rejects(f.run({auth,data}),{code:'not-found'});
});

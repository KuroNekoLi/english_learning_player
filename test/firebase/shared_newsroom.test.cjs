'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { createHash } = require('node:crypto');
const { createSharedNewsroom, createPublicShowcase } = require('../../firebase-functions/src/newsroom/shared-newsroom.cjs');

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

test('public showcase serves only verified synthetic original podcasts and metadata-only teasers', async () => {
  const originalPodcast = {
    ...issue, id: 900, materialId: 'orig_daily_1', kind: 'podcast', publisher: 'ELP Original',
    issuedAt: '2026-12-20T00:35:00+08:00', cover: 'edition/900.jpg',
    analysis: { version: 1, voice: 'synthetic', pace: { wpm: 142 } },
    feature: { title: 'Coffee Shop Deal', zh: '咖啡店採購對話', section: '職場' },
    guide: { topics: ['議價情境'] },
  };
  const thirdPartyPodcast = {
    ...issue, id: 901, materialId: 'ext_podcast', kind: 'podcast', publisher: 'External Show',
    issuedAt: '2026-12-20T00:10:00+08:00',
    analysis: { version: 1, voice: 'authentic', pace: { wpm: 170 } },
    feature: { title: 'External Show', zh: '外部節目', section: '新聞' },
  };
  const newsRow = {
    ...issue, id: 902, materialId: 'bbc_news_1', kind: 'news', publisher: 'BBC',
    issuedAt: '2026-12-20T00:05:00+08:00',
    analysis: { version: 1, voice: 'authentic', pace: { wpm: 165 } },
    feature: { title: 'Market Update', zh: '市場更新', section: '財經' },
    guide: { topics: ['利率決策', '通膨預期'] },
  };
  const rows = [originalPodcast, thirdPartyPodcast, newsRow];
  const json = Buffer.from(JSON.stringify(rows));
  const digest = createHash('sha256').update(json).digest('hex');
  const signed = [];
  let deletedId = '';
  const db = {
    doc: path => ({ path, get: async () => ({ data: () => ({ schemaVersion: 1, indexSha256: digest }) }) }),
    getAll: async (...refs) => refs.map(({ path }) => {
      const mat = path.match(/materials\/([^/]+)/)?.[1] || path.match(/materialDeleted_([^/]+)/)?.[1] || '';
      if (path.includes('/libraryChanges/')) return { exists: mat === deletedId, data: () => null };
      if (path.endsWith('/en')) return { exists: true, data: () => ({ ownerId: 'platform', materialId: mat, sha256: subtitle }) };
      return {
        exists: true,
        data: () => ({
          ownerId: 'platform',
          materialId: mat,
          status: 'cloudReady',
          assetSha256: media,
          storagePath: 'platform/assets/' + mat + '/' + media,
        }),
      };
    }),
  };
  const bucket = {
    file: path => ({
      getMetadata: async () => [{ size: String(json.length) }],
      download: async () => [json],
      getSignedUrl: async (options) => {
        signed.push([path, options.expires]);
        return ['https://storage.googleapis.com/example/' + path];
      },
    }),
  };
  const showcase = createPublicShowcase({ db, bucket, clock: () => now });

  // Unauthenticated index succeeds and strictly isolates original vs third-party content.
  const indexRes = await showcase({ data: { action: 'index' } });
  assert.deepEqual(indexRes.rows.map(r => r.materialId), ['orig_daily_1']);
  assert.match(indexRes.rows[0].publicAudioUrl, /platform\/assets\/orig_daily_1\//);
  assert.match(indexRes.rows[0].cloudCover, /900\.jpg$/);
  assert.deepEqual(indexRes.teasers.map(t => t.materialId), ['ext_podcast', 'bbc_news_1']);
  for (const teaser of indexRes.teasers) {
    assert.equal('srt' in teaser, false);
    assert.equal('cloudCover' in teaser, false);
    assert.equal('publicAudioUrl' in teaser, false);
  }
  assert.ok(signed.every(([, exp]) => exp === now + 5 * 60 * 1000));

  // Original clip & full audio work; non-original clips & audio are strictly denied.
  const clipRes = await showcase({ data: { action: 'clip', materialId: 'orig_daily_1', editionId: revision, cue: 0 } });
  assert.match(clipRes.url, /900-0\.wav$/);
  const audioRes = await showcase({ data: { action: 'audio', materialId: 'orig_daily_1', editionId: revision } });
  assert.match(audioRes.url, /platform\/assets\/orig_daily_1\//);
  await assert.rejects(showcase({ data: { action: 'clip', materialId: 'bbc_news_1', editionId: revision, cue: 0 } }), { code: 'not-found' });
  await assert.rejects(showcase({ data: { action: 'audio', materialId: 'ext_podcast', editionId: revision } }), { code: 'not-found' });
  await assert.rejects(showcase({ data: { action: 'index', date: '2026-12-19' } }), { code: 'invalid-argument' });

  // Deleted original podcast is rejected immediately.
  deletedId = 'orig_daily_1';
  await assert.rejects(showcase({ data: { action: 'audio', materialId: 'orig_daily_1', editionId: revision } }), { code: 'not-found' });
  await assert.rejects(showcase({ data: { action: 'clip', materialId: 'orig_daily_1', editionId: revision, cue: 0 } }), { code: 'not-found' });
});

'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { createHash } = require('node:crypto');
const { createPublicShowcase } = require('../../firebase-functions/src/newsroom/shared-newsroom.cjs');
const { createPublicOgProxy, escapeHtml } = require('../../firebase-functions/src/growth/public-og-proxy.cjs');

const now = Date.parse('2026-12-26T04:00:00Z');
const media = 'a'.repeat(64);
const subtitle = 'b'.repeat(64);
const revision = '1'.repeat(20);

const originalRow = {
  id: 1,
  materialId: 'orig_synth_1',
  editionId: revision,
  kind: 'podcast',
  publisher: 'ELP Original',
  issuedAt: '2026-12-26T08:00:00+08:00',
  audioSha256: media,
  subtitleSha256: subtitle,
  clipCount: 2,
  sound: true,
  srt: '1\n00:00:00,000 --> 00:00:03,000\nLet us cut <corners> safely.\n我們先別偷工減料。\n',
  notes: [{ term: 'cut <corners>', meaning: '偷工減料 "shortcut"' }],
  analysis: { version: 1, voice: 'synthetic', pace: { wpm: 140 } },
  feature: { title: 'Coffee <Deal>', zh: '咖啡採購情境', section: '職場' },
};

const newsRow = {
  ...originalRow,
  id: 2,
  materialId: 'bbc_secret_1',
  kind: 'news',
  publisher: 'BBC',
  srt: 'TOP_SECRET_THIRD_PARTY_TRANSCRIPT',
  notes: [{ term: 'SECRET_TERM', meaning: 'SECRET_MEANING' }],
  analysis: { version: 1, voice: 'authentic', pace: { wpm: 165 } },
  feature: { title: 'SECRET_BBC_HEADLINE', zh: '機密新聞摘要', section: '財經' },
};

function makeFixture() {
  const json = Buffer.from(JSON.stringify([originalRow, newsRow]));
  const digest = createHash('sha256').update(json).digest('hex');
  let deletedId = '';
  const db = {
    doc: (path) => ({
      path,
      get: async () => ({ data: () => ({ schemaVersion: 1, indexSha256: digest }) }),
    }),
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
    file: (path) => ({
      getMetadata: async () => [{ size: String(json.length) }],
      download: async () => [json],
      getSignedUrl: async () => ['https://storage.googleapis.com/example/' + path],
    }),
  };
  return {
    db,
    bucket,
    deleteOriginal: () => { deletedId = originalRow.materialId; },
  };
}

function mockRes() {
  const res = {
    statusCode: 200,
    headers: {},
    body: '',
    status(code) { this.statusCode = code; return this; },
    set(k, v) { this.headers[k.toLowerCase()] = v; return this; },
    send(payload) { this.body = String(payload); return this; },
  };
  return res;
}

test('publicOgProxy serves escaped bilingual SEO page only for verified synthetic originals', async () => {
  const f = makeFixture();
  const proxy = createPublicOgProxy({ db: f.db, bucket: f.bucket, clock: () => now });

  const okRes = mockRes();
  await proxy({ path: '/seo/podcast/orig_synth_1' }, okRes);
  assert.equal(okRes.statusCode, 200);
  assert.match(okRes.body, /Coffee &lt;Deal&gt;/);
  assert.match(okRes.body, /cut &lt;corners&gt;/);
  assert.match(okRes.body, /application\/ld\+json/);
  assert.equal(okRes.body.includes('<script>'), false);
  assert.equal(okRes.body.includes('SECRET_BBC_HEADLINE'), false);

  const leakRes = mockRes();
  await proxy({ path: '/seo/podcast/bbc_secret_1' }, leakRes);
  assert.equal(leakRes.statusCode, 404);
  assert.equal(leakRes.headers['x-robots-tag'], 'noindex, nofollow');
  assert.equal(leakRes.body.includes('TOP_SECRET_THIRD_PARTY_TRANSCRIPT'), false);
  assert.equal(leakRes.body.includes('SECRET_BBC_HEADLINE'), false);

  const challengeRes = mockRes();
  await proxy({ path: '/challenge/bbc_secret_1' }, challengeRes);
  assert.equal(challengeRes.statusCode, 200);
  assert.equal(challengeRes.body.includes('SECRET_BBC_HEADLINE'), false);
  assert.equal(challengeRes.body.includes('TOP_SECRET_THIRD_PARTY_TRANSCRIPT'), false);

  const newsRes = mockRes();
  await proxy({ path: '/news/bbc_secret_1' }, newsRes);
  assert.equal(newsRes.statusCode, 200);
  assert.equal(newsRes.body.includes('SECRET_BBC_HEADLINE'), false);

  const crawlerShare = mockRes();
  await proxy({
    path: '/s/challenge/orig_synth_1',
    headers: { 'user-agent': 'Line/14.0' },
  }, crawlerShare);
  assert.equal(crawlerShare.statusCode, 200);
  assert.equal(crawlerShare.headers.vary, 'User-Agent');
  assert.equal(crawlerShare.headers['cache-control'], 'private, no-store');
  assert.match(crawlerShare.body, /Coffee &lt;Deal&gt;/);

  const browserShare = mockRes();
  await proxy({
    path: '/s/challenge/orig_synth_1',
    originalUrl: '/s/challenge/orig_synth_1?ref=share_challenge',
    headers: { 'user-agent': 'Mozilla/5.0' },
  }, browserShare);
  assert.equal(browserShare.statusCode, 302);
  assert.equal(browserShare.headers.vary, 'User-Agent');
  assert.equal(browserShare.headers['cache-control'], 'private, no-store');
  assert.equal(browserShare.headers.location, '/challenge/orig_synth_1?ref=share_challenge');

  const crawlerNews = mockRes();
  await proxy({
    path: '/s/news/bbc_secret_1',
    headers: { 'user-agent': 'facebookexternalhit/1.1' },
  }, crawlerNews);
  assert.equal(crawlerNews.statusCode, 200);
  assert.equal(crawlerNews.body.includes('SECRET_BBC_HEADLINE'), false);

  const browserNews = mockRes();
  await proxy({
    path: '/s/news/bbc_secret_1',
    originalUrl: '/s/news/bbc_secret_1?ref=share_news',
    headers: { 'user-agent': 'Mozilla/5.0' },
  }, browserNews);
  assert.equal(browserNews.statusCode, 302);
  assert.equal(browserNews.headers.location, '/news/bbc_secret_1?ref=share_news');

  const sitemapRes = mockRes();
  await proxy({ path: '/sitemap-originals.xml' }, sitemapRes);
  assert.equal(sitemapRes.statusCode, 200);
  assert.match(sitemapRes.body, /\/seo\/podcast\/orig_synth_1/);
  assert.equal(sitemapRes.body.includes('bbc_secret_1'), false);

  f.deleteOriginal();
  const goneRes = mockRes();
  await proxy({ path: '/seo/podcast/orig_synth_1' }, goneRes);
  assert.equal(goneRes.statusCode, 404);

  assert.equal(escapeHtml(`a&b<c>"d'`), `a&amp;b&lt;c&gt;&quot;d&#39;`);
});

test('readPublicShowcase enforces App Check only when enabled', async () => {
  const f = makeFixture();
  let enforced = false;
  const showcase = createPublicShowcase({
    db: f.db,
    bucket: f.bucket,
    clock: () => now,
    isAppCheckEnforced: () => enforced,
  });

  const open = await showcase({ data: { action: 'index' } });
  assert.equal(open.rows.length, 1);

  enforced = true;
  await assert.rejects(
    showcase({ data: { action: 'index' } }),
    { code: 'failed-precondition' },
  );
  const withApp = await showcase({ app: { appId: 'web' }, data: { action: 'index' } });
  assert.equal(withApp.rows.length, 1);
});

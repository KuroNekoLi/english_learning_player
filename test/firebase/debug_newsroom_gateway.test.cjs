'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { once } = require('node:events');
const http = require('node:http');
const { Readable } = require('node:stream');
const { randomBytes, scryptSync } = require('node:crypto');

const {
  CURRENT_JSON_OBJECT,
  CURRENT_JSON_PATH,
  createDebugNewsroomHandler,
  parseByteRange,
  verifyPasscode,
} = require('../../firebase-debug-functions/debug-newsroom-gateway.cjs');

const PREVIEW_HOST = 'english-learning-player-auth--debug-abc123.web.app';
const PASSCODE = 'test-passcode-987654';

function makeConfig(expiresAt = '2027-01-19T00:00:00.000Z') {
  const salt = randomBytes(16).toString('hex');
  return {
    version: 1,
    enabled: true,
    passcodeSalt: salt,
    passcodeScrypt: scryptSync(PASSCODE, Buffer.from(salt, 'hex'), 64).toString('hex'),
    sessionSecret: randomBytes(32).toString('base64url'),
    expiresAt,
  };
}

async function withServer(handler, fn) {
  const server = http.createServer((req, res) => {
    handler(req, res).catch((err) => {
      res.statusCode = 500;
      res.end(String(err));
    });
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const { port } = server.address();
  try {
    await fn(`http://127.0.0.1:${port}`);
  } finally {
    await new Promise((resolve) => server.close(resolve));
  }
}

function makeFixture({ config, objects }) {
  return createDebugNewsroomHandler({
    readConfig: async () => config,
    readObjectInfo: async (path) => (objects.has(path) ? { size: objects.get(path).length } : null),
    openObjectStream: (path, opts) => {
      const buf = objects.get(path);
      return Readable.from(opts ? buf.subarray(opts.start, opts.end + 1) : buf);
    },
    clock: () => Date.parse('2026-12-20T04:00:00.000Z'),
    failureDelayMs: 0,
  });
}

test('parseByteRange handles full, suffix, open-ended, and invalid ranges', () => {
  assert.deepEqual(parseByteRange('bytes=0-3', 10), { start: 0, end: 3 });
  assert.deepEqual(parseByteRange('bytes=6-', 10), { start: 6, end: 9 });
  assert.deepEqual(parseByteRange('bytes=-4', 10), { start: 6, end: 9 });
  assert.deepEqual(parseByteRange('bytes=10-12', 10), { invalid: true });
  assert.deepEqual(parseByteRange('bytes=5-2', 10), { invalid: true });
  assert.deepEqual(parseByteRange('items=0-2', 10), { invalid: true });
});

test('unauthorized requests cannot fetch current.json, audio, images, or subtitles', async () => {
  const rev = 'a1b2c3d4e5f60718293a';
  const objects = new Map([
    [CURRENT_JSON_OBJECT, Buffer.from('[{"id":1,"srt":"secret"}]')],
    [`debug-editions/active/edition/${rev}/100-0.wav`, Buffer.from('RIFF0123456789WAVE')],
    [`debug-editions/active/edition/${rev}/100.png`, Buffer.from('PNGDATA')],
  ]);
  const handler = makeFixture({ config: makeConfig(), objects });

  await withServer(handler, async (base) => {
    const hostRes = await fetch(`${base}${CURRENT_JSON_PATH}`, {
      headers: { host: 'english-learning-player-auth.web.app' },
    });
    assert.equal(hostRes.status, 403);

    for (const p of [
      CURRENT_JSON_PATH,
      `/edition/${rev}/100-0.wav`,
      `/edition/${rev}/100-a1b2c3d4e5f60718.m4a`,
      `/edition/${rev}/100.png`,
      '/__debug/status',
    ]) {
      const r = await fetch(`${base}${p}`, {
        headers: { 'x-forwarded-host': PREVIEW_HOST },
      });
      assert.equal(r.status, 401, `expected 401 for ${p}`);
      assert.match(r.headers.get('cache-control') || '', /no-store/);
      assert.doesNotMatch(await r.text(), /secret|RIFF|PNGDATA/);
    }
  });
});

test('login flow sets __session cookie, supports Range 206 audio, blocks traversal, and logout clears', async () => {
  const rev = 'a1b2c3d4e5f60718293a';
  const wav = Buffer.from('0123456789ABCDEF');
  const objects = new Map([
    [CURRENT_JSON_OBJECT, Buffer.from('[{"id":100}]')],
    [`debug-editions/active/edition/${rev}/100-0.wav`, wav],
    [`debug-editions/active/edition/${rev}/100-a1b2c3d4e5f60718.m4a`, wav],
  ]);
  const config = makeConfig();
  assert.equal(verifyPasscode(PASSCODE, config), true);
  assert.equal(verifyPasscode('wrong', config), false);
  const handler = makeFixture({ config, objects });

  await withServer(handler, async (base) => {
    const csrfBad = await fetch(`${base}/__debug/session`, {
      method: 'POST',
      headers: {
        'x-forwarded-host': PREVIEW_HOST,
        origin: 'https://evil.example',
        'content-type': 'application/json',
        accept: 'application/json',
      },
      body: JSON.stringify({ passcode: PASSCODE }),
    });
    assert.equal(csrfBad.status, 403);

    const badPass = await fetch(`${base}/__debug/session`, {
      method: 'POST',
      headers: {
        'x-forwarded-host': PREVIEW_HOST,
        origin: `https://${PREVIEW_HOST}`,
        'content-type': 'application/json',
        accept: 'application/json',
      },
      body: JSON.stringify({ passcode: 'wrong' }),
    });
    assert.equal(badPass.status, 401);

    const loginRes = await fetch(`${base}/__debug/session`, {
      method: 'POST',
      headers: {
        'x-forwarded-host': PREVIEW_HOST,
        origin: `https://${PREVIEW_HOST}`,
        'content-type': 'application/json',
        accept: 'application/json',
      },
      body: JSON.stringify({ passcode: PASSCODE }),
    });
    assert.equal(loginRes.status, 200);
    const setCookie = loginRes.headers.get('set-cookie') || '';
    assert.match(setCookie, /^__session=/);
    assert.match(setCookie, /HttpOnly/);
    assert.match(setCookie, /Secure/);
    assert.match(setCookie, /SameSite=Lax/);
    const cookie = setCookie.split(';')[0];

    const statusRes = await fetch(`${base}/__debug/status`, {
      headers: { 'x-forwarded-host': PREVIEW_HOST, cookie },
    });
    assert.equal(statusRes.status, 200);

    const jsonRes = await fetch(`${base}${CURRENT_JSON_PATH}`, {
      headers: { 'x-forwarded-host': PREVIEW_HOST, cookie },
    });
    assert.equal(jsonRes.status, 200);
    assert.equal(await jsonRes.text(), '[{"id":100}]');
    assert.match(jsonRes.headers.get('cache-control') || '', /private,\s*no-store/);
    assert.match(jsonRes.headers.get('vary') || '', /Cookie/i);

    const rangeRes = await fetch(`${base}/edition/${rev}/100-0.wav`, {
      headers: {
        'x-forwarded-host': PREVIEW_HOST,
        cookie,
        range: 'bytes=4-9',
      },
    });
    assert.equal(rangeRes.status, 206);
    assert.equal(rangeRes.headers.get('content-range'), 'bytes 4-9/16');
    assert.equal(rangeRes.headers.get('accept-ranges'), 'bytes');
    assert.equal(await rangeRes.text(), '456789');

    const original = await fetch(`${base}/edition/${rev}/100-a1b2c3d4e5f60718.m4a`, {
      headers: { 'x-forwarded-host': PREVIEW_HOST, cookie, range: 'bytes=2-5' },
    });
    assert.equal(original.status, 206);
    assert.equal(original.headers.get('content-type'), 'audio/mp4');
    assert.equal(await original.text(), '2345');

    const badPathRes = await fetch(`${base}/edition/${rev}/manifest.json`, {
      headers: { 'x-forwarded-host': PREVIEW_HOST, cookie },
    });
    assert.equal(badPathRes.status, 404);

    const logoutRes = await fetch(`${base}/__debug/logout`, {
      headers: {
        'x-forwarded-host': PREVIEW_HOST,
        cookie,
        accept: 'application/json',
      },
    });
    assert.equal(logoutRes.status, 200);
    assert.match(logoutRes.headers.get('set-cookie') || '', /Max-Age=0/);
  });
});

test('expired config rejects login and previously issued sessions', async () => {
  const handler = makeFixture({
    config: makeConfig('2026-12-19T00:00:00.000Z'),
    objects: new Map([[CURRENT_JSON_OBJECT, Buffer.from('[]')]]),
  });
  await withServer(handler, async (base) => {
    const res = await fetch(`${base}/__debug/login`, {
      headers: { 'x-forwarded-host': PREVIEW_HOST },
    });
    assert.equal(res.status, 403);
    const dataRes = await fetch(`${base}${CURRENT_JSON_PATH}`, {
      headers: { 'x-forwarded-host': PREVIEW_HOST },
    });
    assert.equal(dataRes.status, 403);
  });
});

test('iOS Safari Origin: null form POST succeeds with signed csrf token and fails without it', async () => {
  const handler = makeFixture({
    config: makeConfig(),
    objects: new Map([[CURRENT_JSON_OBJECT, Buffer.from('[{"id":1}]')]]),
  });
  await withServer(handler, async (base) => {
    const pageRes = await fetch(`${base}/__debug/login`, {
      headers: { 'x-forwarded-host': PREVIEW_HOST },
    });
    assert.equal(pageRes.status, 200);
    const html = await pageRes.text();
    const match = /name="csrf"\s+value="([^"]+)"/.exec(html);
    assert.ok(match && match[1], 'expected hidden csrf token in login HTML');

    const noCsrf = await fetch(`${base}/__debug/session`, {
      method: 'POST',
      headers: {
        'x-forwarded-host': PREVIEW_HOST,
        origin: 'null',
        'content-type': 'application/x-www-form-urlencoded',
      },
      body: new URLSearchParams({ passcode: PASSCODE }),
      redirect: 'manual',
    });
    assert.equal(noCsrf.status, 403);
    assert.match(noCsrf.headers.get('content-type') || '', /text\/html/);

    const okRes = await fetch(`${base}/__debug/session`, {
      method: 'POST',
      headers: {
        'x-forwarded-host': PREVIEW_HOST,
        origin: 'null',
        'content-type': 'application/x-www-form-urlencoded',
      },
      body: new URLSearchParams({ passcode: PASSCODE, csrf: match[1] }),
      redirect: 'manual',
    });
    assert.equal(okRes.status, 303);
    assert.equal(okRes.headers.get('location'), '/');
    assert.match(okRes.headers.get('set-cookie') || '', /^__session=/);
  });
});

'use strict';

const { createHash, createHmac, randomBytes, scryptSync, timingSafeEqual } = require('node:crypto');

const CONFIG_OBJECT = 'debug-editions/config.json';
const ACTIVE_PREFIX = 'debug-editions/active';
const CURRENT_JSON_PATH = '/assets/assets/newsroom/current.json';
const CURRENT_JSON_OBJECT = `${ACTIVE_PREFIX}/current.json`;
const SESSION_COOKIE_NAME = '__session';
const DEFAULT_SESSION_MAX_AGE_SEC = 7 * 24 * 60 * 60;
const CONFIG_CACHE_TTL_MS = 30 * 1000;
const FAILURE_WINDOW_MS = 10 * 60 * 1000;
const MAX_FAILURES_PER_WINDOW = 20;
const MAX_MEDIA_BYTES = 16 * 1024 * 1024;
const DEFAULT_ALLOWED_HOST_RE = /^english-learning-player-auth--[a-z0-9-]+\.(?:web\.app|firebaseapp\.com)$/i;
const EDITION_FILE_RE = /^\/edition\/([0-9a-f]{20})\/([0-9]+(?:-[0-9]+)?\.(?:wav|png|jpg|jpeg|webp)|[0-9]+-[0-9a-f]{16}\.m4a)$/;

const MIME_BY_EXT = {
  wav: 'audio/wav',
  m4a: 'audio/mp4',
  png: 'image/png',
  jpg: 'image/jpeg',
  jpeg: 'image/jpeg',
  webp: 'image/webp',
};

function base64UrlEncode(buffer) {
  return Buffer.from(buffer).toString('base64url');
}

function base64UrlDecode(text) {
  if (typeof text !== 'string' || !/^[A-Za-z0-9_-]+$/.test(text)) return null;
  try {
    return Buffer.from(text, 'base64url');
  } catch {
    return null;
  }
}

function parseCookies(headerValue) {
  const result = Object.create(null);
  if (typeof headerValue !== 'string' || !headerValue) return result;
  for (const part of headerValue.split(';')) {
    const idx = part.indexOf('=');
    if (idx <= 0) continue;
    const key = part.slice(0, idx).trim();
    const val = part.slice(idx + 1).trim();
    if (key) result[key] = val;
  }
  return result;
}

function deriveSigningKey(config) {
  return createHash('sha256')
    .update(`elp-debug-session-v1:${config.sessionSecret}:${config.expiresAt}:${config.passcodeScrypt}`)
    .digest();
}

function signSessionToken(config, nowMs, maxAgeSec = DEFAULT_SESSION_MAX_AGE_SEC) {
  const configExpiresMs = Date.parse(config.expiresAt);
  const exp = Math.min(nowMs + maxAgeSec * 1000, configExpiresMs);
  const payload = base64UrlEncode(JSON.stringify({
    v: 1,
    exp,
    nonce: randomBytes(8).toString('hex'),
  }));
  const sig = createHmac('sha256', deriveSigningKey(config))
    .update(payload)
    .digest('base64url');
  return { token: `${payload}.${sig}`, exp, maxAgeSec: Math.max(0, Math.floor((exp - nowMs) / 1000)) };
}

function verifySessionToken(token, config, nowMs) {
  if (typeof token !== 'string') return null;
  const parts = token.split('.');
  if (parts.length !== 2) return null;
  const [payload, sig] = parts;
  if (!payload || !sig || !/^[A-Za-z0-9_-]+$/.test(payload) || !/^[A-Za-z0-9_-]+$/.test(sig)) {
    return null;
  }
  const expectedSig = createHmac('sha256', deriveSigningKey(config))
    .update(payload)
    .digest();
  const actualSig = base64UrlDecode(sig);
  if (!actualSig || actualSig.length !== expectedSig.length || !timingSafeEqual(actualSig, expectedSig)) {
    return null;
  }
  const rawPayload = base64UrlDecode(payload);
  if (!rawPayload) return null;
  let parsed;
  try {
    parsed = JSON.parse(rawPayload.toString('utf8'));
  } catch {
    return null;
  }
  if (!parsed || parsed.v !== 1 || !Number.isFinite(parsed.exp)) return null;
  const configExpiresMs = Date.parse(config.expiresAt);
  if (nowMs >= parsed.exp || nowMs >= configExpiresMs) return null;
  return { exp: parsed.exp };
}

function verifyPasscode(submitted, config) {
  if (typeof submitted !== 'string' || submitted.length < 1 || submitted.length > 512) {
    return false;
  }
  if (typeof config.passcodeSalt !== 'string' || !/^[a-f0-9]{32,128}$/i.test(config.passcodeSalt)) {
    return false;
  }
  if (typeof config.passcodeScrypt !== 'string' || !/^[a-f0-9]{128}$/i.test(config.passcodeScrypt)) {
    return false;
  }
  const expected = Buffer.from(config.passcodeScrypt, 'hex');
  const actual = scryptSync(submitted, Buffer.from(config.passcodeSalt, 'hex'), 64);
  return actual.length === expected.length && timingSafeEqual(actual, expected);
}

function parseByteRange(rangeHeader, totalSize) {
  if (!rangeHeader || typeof rangeHeader !== 'string') return null;
  const match = /^bytes=(\d*)-(\d*)$/.exec(rangeHeader.trim());
  if (!match) return { invalid: true };
  const [, rawStart, rawEnd] = match;
  if (rawStart === '' && rawEnd === '') return { invalid: true };
  if (totalSize <= 0) return { invalid: true };
  if (rawStart === '') {
    const suffix = Number(rawEnd);
    if (!Number.isSafeInteger(suffix) || suffix <= 0) return { invalid: true };
    const start = Math.max(0, totalSize - suffix);
    return { start, end: totalSize - 1 };
  }
  const start = Number(rawStart);
  const end = rawEnd === '' ? totalSize - 1 : Math.min(Number(rawEnd), totalSize - 1);
  if (!Number.isSafeInteger(start) || !Number.isSafeInteger(end) || start < 0 || start >= totalSize || start > end) {
    return { invalid: true };
  }
  return { start, end };
}

function isValidConfig(cfg) {
  return Boolean(
    cfg &&
    cfg.version === 1 &&
    cfg.enabled !== false &&
    typeof cfg.passcodeSalt === 'string' &&
    /^[a-f0-9]{32,128}$/i.test(cfg.passcodeSalt) &&
    typeof cfg.passcodeScrypt === 'string' &&
    /^[a-f0-9]{128}$/i.test(cfg.passcodeScrypt) &&
    typeof cfg.sessionSecret === 'string' &&
    cfg.sessionSecret.length >= 32 &&
    typeof cfg.expiresAt === 'string' &&
    Number.isFinite(Date.parse(cfg.expiresAt)),
  );
}

function securityHeaders(res) {
  res.setHeader('Cache-Control', 'private, no-store');
  res.setHeader('Pragma', 'no-cache');
  res.setHeader('Vary', 'Cookie');
  res.setHeader('X-Robots-Tag', 'noindex, nofollow');
  res.setHeader('X-Content-Type-Options', 'nosniff');
  res.setHeader('Cross-Origin-Resource-Policy', 'same-origin');
}

function firstHeaderValue(value) {
  if (Array.isArray(value)) return String(value[0] || '');
  return typeof value === 'string' ? value.split(',')[0].trim() : '';
}

function extractRequestHost(req) {
  return (
    firstHeaderValue(req.headers['x-fh-requested-host']) ||
    firstHeaderValue(req.headers['x-forwarded-host']) ||
    firstHeaderValue(req.headers.host)
  );
}

function extractClientKey(req) {
  return firstHeaderValue(req.headers['x-forwarded-for']) || req.socket?.remoteAddress || 'unknown';
}

function escapeHtml(text) {
  return String(text).replace(/[&<>"']/g, (ch) => ({
    '&': '&amp;',
    '<': '&lt;',
    '>': '&gt;',
    '"': '&quot;',
    "'": '&#39;',
  })[ch]);
}

function signCsrfToken(config, host, nowMs, ttlSec = 3600) {
  const exp = nowMs + ttlSec * 1000;
  const nonce = randomBytes(8).toString('hex');
  const payload = base64UrlEncode(JSON.stringify({ v: 1, h: host.toLowerCase(), exp, n: nonce }));
  const sig = createHmac('sha256', deriveSigningKey(config))
    .update(`csrf:${payload}`)
    .digest('base64url');
  return `${payload}.${sig}`;
}

function verifyCsrfToken(token, config, host, nowMs) {
  if (typeof token !== 'string') return false;
  const parts = token.split('.');
  if (parts.length !== 2) return false;
  const [payload, sig] = parts;
  if (!payload || !sig || !/^[A-Za-z0-9_-]+$/.test(payload) || !/^[A-Za-z0-9_-]+$/.test(sig)) {
    return false;
  }
  const expectedSig = createHmac('sha256', deriveSigningKey(config))
    .update(`csrf:${payload}`)
    .digest();
  const actualSig = base64UrlDecode(sig);
  if (!actualSig || actualSig.length !== expectedSig.length || !timingSafeEqual(actualSig, expectedSig)) {
    return false;
  }
  const raw = base64UrlDecode(payload);
  if (!raw) return false;
  try {
    const parsed = JSON.parse(raw.toString('utf8'));
    return Boolean(
      parsed &&
      parsed.v === 1 &&
      typeof parsed.h === 'string' &&
      parsed.h === host.toLowerCase() &&
      Number.isFinite(parsed.exp) &&
      nowMs < parsed.exp,
    );
  } catch {
    return false;
  }
}

function loginPageHtml({ error = '', expired = false, expiresAt = '', csrf = '' } = {}) {
  const notice = expired
    ? '<p class="notice error">此 Debug 預覽連結已到期，請重新部署預覽頻道或聯絡擁有者更新期限。</p>'
    : error
      ? `<p class="notice error">${escapeHtml(error)}</p>`
      : '';
  const expiryHint = !expired && expiresAt
    ? `<p class="meta">有效期至 ${escapeHtml(expiresAt)}</p>`
    : '';
  return `<!doctype html>
<html lang="zh-Hant">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <meta name="robots" content="noindex, nofollow">
  <title>ELP Debug 預覽解鎖</title>
  <style>
    :root {
      color-scheme: light dark;
      --bg: #f6f4ef;
      --card: #ffffff;
      --ink: #1d1b18;
      --muted: #5d574e;
      --line: #ddd6ca;
      --accent: #1d4e89;
      --accent-ink: #ffffff;
      --err-bg: #fdecec;
      --err-ink: #8f1d1d;
    }
    @media (prefers-color-scheme: dark) {
      :root {
        --bg: #141311;
        --card: #1f1d1a;
        --ink: #f3efe7;
        --muted: #b5aca0;
        --line: #38332c;
        --accent: #6ea8fe;
        --accent-ink: #0f172a;
        --err-bg: #3b1919;
        --err-ink: #ffb4b4;
      }
    }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      min-height: 100dvh;
      display: grid;
      place-items: center;
      padding: 20px;
      background: var(--bg);
      color: var(--ink);
      font-family: system-ui, -apple-system, "Segoe UI", "Noto Sans TC", sans-serif;
    }
    main {
      width: min(100%, 420px);
      background: var(--card);
      border: 1px solid var(--line);
      border-radius: 16px;
      padding: 28px 24px;
      box-shadow: 0 12px 32px rgba(0, 0, 0, 0.08);
    }
    .kicker {
      margin: 0 0 8px;
      font-size: 12px;
      letter-spacing: 0.14em;
      text-transform: uppercase;
      color: var(--muted);
    }
    h1 {
      margin: 0 0 10px;
      font-size: 24px;
      line-height: 1.25;
    }
    p.desc {
      margin: 0 0 20px;
      color: var(--muted);
      font-size: 14px;
      line-height: 1.6;
    }
    label {
      display: block;
      font-size: 14px;
      font-weight: 600;
      margin-bottom: 8px;
    }
    input[type="password"] {
      width: 100%;
      min-height: 48px;
      padding: 12px 14px;
      border-radius: 10px;
      border: 1px solid var(--line);
      background: transparent;
      color: var(--ink);
      font-size: 16px;
      margin-bottom: 14px;
    }
    button {
      width: 100%;
      min-height: 48px;
      border: 0;
      border-radius: 10px;
      background: var(--accent);
      color: var(--accent-ink);
      font-size: 16px;
      font-weight: 600;
      cursor: pointer;
    }
    button:disabled { opacity: 0.55; cursor: not-allowed; }
    .notice.error {
      margin: 0 0 16px;
      padding: 10px 12px;
      border-radius: 10px;
      background: var(--err-bg);
      color: var(--err-ink);
      font-size: 14px;
      line-height: 1.5;
    }
    .meta {
      margin: 16px 0 0;
      font-size: 12px;
      color: var(--muted);
    }
  </style>
</head>
<body>
  <main>
    <p class="kicker">ELP Debug Preview</p>
    <h1>輸入預覽通關碼</h1>
    <p class="desc">此預覽站包含受保護的試用教材音訊、圖片與字幕。驗證後僅限本裝置瀏覽器存取，不會公開快取或影響正式站。</p>
    ${notice}
    <form method="post" action="/__debug/session">
      <input type="hidden" name="csrf" value="${escapeHtml(csrf)}">
      <label for="passcode">通關碼</label>
      <input id="passcode" name="passcode" type="password" autocomplete="current-password" required autofocus ${expired ? 'disabled' : ''}>
      <button type="submit" ${expired ? 'disabled' : ''}>解鎖並進入 Debug 網站</button>
    </form>
    ${expiryHint}
  </main>
</body>
</html>`;
}

function sendJson(res, status, body) {
  const raw = JSON.stringify(body);
  res.statusCode = status;
  res.setHeader('Content-Type', 'application/json; charset=utf-8');
  res.setHeader('Content-Length', Buffer.byteLength(raw));
  res.end(raw);
}

function sendHtml(res, status, html) {
  res.statusCode = status;
  res.setHeader('Content-Type', 'text/html; charset=utf-8');
  res.setHeader('Referrer-Policy', 'same-origin');
  res.setHeader('Content-Security-Policy', "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'");
  res.setHeader('X-Frame-Options', 'DENY');
  res.setHeader('Content-Length', Buffer.byteLength(html));
  res.end(html);
}

function wantsJson(req) {
  const accept = firstHeaderValue(req.headers.accept).toLowerCase();
  const ct = firstHeaderValue(req.headers['content-type']).toLowerCase();
  return accept.includes('application/json') || ct.includes('application/json');
}

function readRawBody(req) {
  if (Buffer.isBuffer(req.rawBody)) return Promise.resolve(req.rawBody);
  if (req.body && typeof req.body === 'object' && Object.keys(req.body).length > 0) {
    return Promise.resolve(null);
  }
  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0;
    req.on('data', (chunk) => {
      size += chunk.length;
      if (size > 8192) {
        reject(new Error('Body too large'));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => resolve(Buffer.concat(chunks)));
    req.on('error', reject);
  });
}

async function readSubmittedFields(req) {
  const fromObject = (obj) => ({
    passcode: typeof obj?.passcode === 'string' ? obj.passcode.trim() : '',
    csrf: typeof obj?.csrf === 'string' ? obj.csrf.trim() : '',
  });
  if (req.body && typeof req.body === 'object' && ('passcode' in req.body || 'csrf' in req.body)) {
    return fromObject(req.body);
  }
  const ct = firstHeaderValue(req.headers['content-type']).toLowerCase();
  const parseText = (text) => {
    if (ct.includes('application/json')) return fromObject(JSON.parse(text));
    const params = new URLSearchParams(text);
    return {
      passcode: params.get('passcode')?.trim() || '',
      csrf: params.get('csrf')?.trim() || '',
    };
  };
  if (typeof req.body === 'string') return parseText(req.body);
  const raw = await readRawBody(req);
  if (!raw || raw.length === 0) return { passcode: '', csrf: '' };
  return parseText(raw.toString('utf8'));
}

function createDebugNewsroomHandler({
  readConfig,
  resolveIndex = async () => CURRENT_JSON_OBJECT,
  readObjectInfo,
  openObjectStream,
  clock = Date.now,
  allowedHostRe = DEFAULT_ALLOWED_HOST_RE,
  configTtlMs = CONFIG_CACHE_TTL_MS,
  failureDelayMs = 300,
}) {
  let cachedConfig = null;
  let cachedAt = 0;
  const failures = new Map();

  async function loadConfig() {
    const now = clock();
    if (cachedConfig && now - cachedAt < configTtlMs) {
      return cachedConfig;
    }
    const cfg = await readConfig();
    if (!isValidConfig(cfg)) {
      cachedConfig = null;
      cachedAt = 0;
      return null;
    }
    cachedConfig = cfg;
    cachedAt = now;
    return cfg;
  }

  function recordFailure(clientKey, now) {
    const prev = failures.get(clientKey);
    if (!prev || now - prev.start > FAILURE_WINDOW_MS) {
      failures.set(clientKey, { start: now, count: 1 });
      return 1;
    }
    prev.count += 1;
    return prev.count;
  }

  function isRateLimited(clientKey, now) {
    const prev = failures.get(clientKey);
    if (!prev) return false;
    if (now - prev.start > FAILURE_WINDOW_MS) {
      failures.delete(clientKey);
      return false;
    }
    return prev.count >= MAX_FAILURES_PER_WINDOW;
  }

  function isAllowedOriginUrl(rawUrl) {
    if (!rawUrl || rawUrl.toLowerCase() === 'null') return null;
    try {
      const parsed = new URL(rawUrl);
      return parsed.protocol === 'https:' && allowedHostRe.test(parsed.host);
    } catch {
      return false;
    }
  }

  function isSameOriginPost(req, host, config, csrfToken, now) {
    const fetchSite = firstHeaderValue(req.headers['sec-fetch-site']).toLowerCase();
    const originCheck = isAllowedOriginUrl(firstHeaderValue(req.headers.origin));
    if (originCheck === false) return false;
    if (originCheck === true) return true;
    // iOS Safari / strict privacy WebViews can send Origin: null (or omit Origin) on form POSTs.
    if (csrfToken && verifyCsrfToken(csrfToken, config, host, now)) {
      return true;
    }
    const refererCheck = isAllowedOriginUrl(firstHeaderValue(req.headers.referer));
    if (refererCheck === true) return true;
    if (fetchSite === 'same-origin') return true;
    if (fetchSite === 'cross-site') return false;
    return false;
  }

  async function streamProtectedObject(req, res, objectPath, contentType, { allowRange }) {
    const info = await readObjectInfo(objectPath);
    if (!info || !Number.isSafeInteger(info.size) || info.size < 0 || info.size > MAX_MEDIA_BYTES) {
      return sendJson(res, 404, { error: 'not_found' });
    }
    const size = info.size;
    res.setHeader('Content-Type', contentType);
    if (allowRange) {
      res.setHeader('Accept-Ranges', 'bytes');
      const range = parseByteRange(firstHeaderValue(req.headers.range), size);
      if (range?.invalid) {
        res.statusCode = 416;
        res.setHeader('Content-Range', `bytes */${size}`);
        return res.end();
      }
      if (range) {
        res.statusCode = 206;
        res.setHeader('Content-Range', `bytes ${range.start}-${range.end}/${size}`);
        res.setHeader('Content-Length', range.end - range.start + 1);
        if (req.method === 'HEAD') return res.end();
        const stream = openObjectStream(objectPath, { start: range.start, end: range.end });
        stream.on('error', () => {
          if (!res.headersSent) sendJson(res, 502, { error: 'upstream_error' });
          else res.destroy();
        });
        return stream.pipe(res);
      }
    }
    res.statusCode = 200;
    res.setHeader('Content-Length', size);
    if (req.method === 'HEAD') return res.end();
    const stream = openObjectStream(objectPath);
    stream.on('error', () => {
      if (!res.headersSent) sendJson(res, 502, { error: 'upstream_error' });
      else res.destroy();
    });
    return stream.pipe(res);
  }

  return async function handleDebugNewsroomRequest(req, res) {
    securityHeaders(res);
    const host = extractRequestHost(req);
    if (!host || !allowedHostRe.test(host)) {
      return sendJson(res, 403, { error: 'forbidden_host' });
    }
    let url;
    try {
      url = new URL(req.url || '/', `https://${host}`);
    } catch {
      return sendJson(res, 400, { error: 'invalid_url' });
    }
    const pathname = url.pathname;
    const method = (req.method || 'GET').toUpperCase();

    if (pathname === '/__debug/logout' && (method === 'GET' || method === 'POST')) {
      res.setHeader('Set-Cookie', `${SESSION_COOKIE_NAME}=; HttpOnly; Secure; SameSite=Lax; Path=/; Max-Age=0`);
      if (wantsJson(req)) return sendJson(res, 200, { ok: true });
      res.statusCode = 303;
      res.setHeader('Location', '/__debug/login');
      return res.end();
    }

    let config;
    try {
      config = await loadConfig();
    } catch {
      return sendJson(res, 503, { error: 'config_unavailable' });
    }
    if (!config) {
      return sendJson(res, 503, { error: 'preview_not_configured' });
    }

    const now = clock();
    const expired = now >= Date.parse(config.expiresAt);
    const cookies = parseCookies(firstHeaderValue(req.headers.cookie));
    const session = expired ? null : verifySessionToken(cookies[SESSION_COOKIE_NAME], config, now);

    if (pathname === '/__debug/login' && method === 'GET') {
      if (session) {
        res.statusCode = 303;
        res.setHeader('Location', '/');
        return res.end();
      }
      return sendHtml(
        res,
        expired ? 403 : 200,
        loginPageHtml({
          expired,
          expiresAt: config.expiresAt,
          csrf: expired ? '' : signCsrfToken(config, host, now),
        }),
      );
    }

    if (pathname === '/__debug/status' && (method === 'GET' || method === 'HEAD')) {
      if (expired) return sendJson(res, 403, { authorized: false, error: 'expired' });
      if (!session) return sendJson(res, 401, { authorized: false });
      return sendJson(res, 200, {
        authorized: true,
        expiresAt: new Date(session.exp).toISOString(),
      });
    }

    if (pathname === '/__debug/session' && method === 'POST') {
      if (expired) {
        if (wantsJson(req)) return sendJson(res, 403, { error: 'expired' });
        return sendHtml(res, 403, loginPageHtml({ expired: true }));
      }
      let fields;
      try {
        fields = await readSubmittedFields(req);
      } catch {
        return sendJson(res, 400, { error: 'invalid_body' });
      }
      const { passcode, csrf } = fields;
      const freshCsrf = signCsrfToken(config, host, now);
      if (!isSameOriginPost(req, host, config, csrf, now)) {
        if (wantsJson(req)) return sendJson(res, 403, { error: 'csrf_rejected' });
        return sendHtml(res, 403, loginPageHtml({
          error: '頁面驗證已失效，請重新輸入通關碼。',
          expiresAt: config.expiresAt,
          csrf: freshCsrf,
        }));
      }
      const clientKey = extractClientKey(req);
      if (isRateLimited(clientKey, now)) {
        if (wantsJson(req)) return sendJson(res, 429, { error: 'too_many_attempts' });
        return sendHtml(res, 429, loginPageHtml({ error: '嘗試次數過多，請稍後再試。', expiresAt: config.expiresAt, csrf: freshCsrf }));
      }
      if (!verifyPasscode(passcode, config)) {
        recordFailure(clientKey, now);
        if (failureDelayMs > 0) {
          await new Promise((resolve) => setTimeout(resolve, failureDelayMs));
        }
        if (wantsJson(req)) return sendJson(res, 401, { error: 'invalid_passcode' });
        return sendHtml(res, 401, loginPageHtml({ error: '通關碼錯誤，請再試一次。', expiresAt: config.expiresAt, csrf: freshCsrf }));
      }
      failures.delete(clientKey);
      const issued = signSessionToken(config, now);
      res.setHeader(
        'Set-Cookie',
        `${SESSION_COOKIE_NAME}=${issued.token}; HttpOnly; Secure; SameSite=Lax; Path=/; Max-Age=${issued.maxAgeSec}`,
      );
      if (wantsJson(req)) {
        return sendJson(res, 200, { ok: true, expiresAt: new Date(issued.exp).toISOString() });
      }
      res.statusCode = 303;
      res.setHeader('Location', '/');
      return res.end();
    }

    if (pathname === CURRENT_JSON_PATH && (method === 'GET' || method === 'HEAD')) {
      if (expired) return sendJson(res, 403, { error: 'expired' });
      if (!session) return sendJson(res, 401, { error: 'unauthorized' });
      return streamProtectedObject(req, res, await resolveIndex(), 'application/json; charset=utf-8', {
        allowRange: false,
      });
    }

    const match = EDITION_FILE_RE.exec(pathname);
    if (match && (method === 'GET' || method === 'HEAD')) {
      if (expired) return sendJson(res, 403, { error: 'expired' });
      if (!session) return sendJson(res, 401, { error: 'unauthorized' });
      const [, revision, filename] = match;
      const ext = filename.split('.').at(-1);
      const objectPath = `${ACTIVE_PREFIX}/edition/${revision}/${filename}`;
      return streamProtectedObject(req, res, objectPath, MIME_BY_EXT[ext], {
        allowRange: true,
      });
    }

    return sendJson(res, 404, { error: 'not_found' });
  };
}

function createStorageDebugGateway({ bucket, db }) {
  return createDebugNewsroomHandler({
    async resolveIndex() {
      const snapshot = await db.doc('platformCatalog/v1/newsroom/debug').get();
      if (!snapshot.exists) return CURRENT_JSON_OBJECT;
      const digest = snapshot.data()?.indexSha256;
      if (!/^[a-f0-9]{64}$/.test(digest || '')) throw new Error('Invalid preview pointer');
      return ACTIVE_PREFIX + '/indexes/' + digest + '.json';
    },
    async readConfig() {
      const file = bucket.file(CONFIG_OBJECT);
      const [exists] = await file.exists();
      if (!exists) return null;
      const [buf] = await file.download();
      return JSON.parse(buf.toString('utf8'));
    },
    async readObjectInfo(objectPath) {
      const file = bucket.file(objectPath);
      const [exists] = await file.exists();
      if (!exists) return null;
      const [metadata] = await file.getMetadata();
      return { size: Number(metadata.size) };
    },
    openObjectStream(objectPath, opts) {
      const file = bucket.file(objectPath);
      return opts ? file.createReadStream({ start: opts.start, end: opts.end }) : file.createReadStream();
    },
  });
}

module.exports = {
  CONFIG_OBJECT,
  ACTIVE_PREFIX,
  CURRENT_JSON_PATH,
  CURRENT_JSON_OBJECT,
  SESSION_COOKIE_NAME,
  parseByteRange,
  verifyPasscode,
  signSessionToken,
  verifySessionToken,
  createDebugNewsroomHandler,
  createStorageDebugGateway,
};

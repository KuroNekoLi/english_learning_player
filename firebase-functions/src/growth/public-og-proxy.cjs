'use strict';

const {
  createIndexLoader,
  sourceRefs,
  authorized,
  isPublicOriginal,
} = require('../newsroom/shared-newsroom.cjs');

const idPattern = /^[A-Za-z0-9_-]{1,128}$/;
const crawlerPattern =
  /facebookexternalhit|facebot|line|twitterbot|slackbot|discordbot|telegrambot|whatsapp|linkedinbot|googlebot|bingbot|threads|meta-externalagent|applebot|kakaotalk|pinterest/i;

function isSocialCrawler(userAgent) {
  return typeof userAgent === 'string' && crawlerPattern.test(userAgent);
}

function escapeHtml(text) {
  return String(text ?? '')
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#39;');
}

function extractBilingualHighlights(srt, notes, limit = 6) {
  const out = [];
  if (Array.isArray(notes)) {
    for (const note of notes) {
      const en = typeof note?.term === 'string' ? note.term.trim() : '';
      const zh = typeof note?.meaning === 'string' ? note.meaning.trim() : '';
      if (en) out.push({ en, zh });
      if (out.length >= limit) return out;
    }
  }
  if (typeof srt === 'string' && srt.trim()) {
    const blocks = srt.split(/\r?\n\r?\n+/);
    for (const block of blocks) {
      const lines = block
        .split(/\r?\n/)
        .map((l) => l.trim())
        .filter((l) => l && !/^\d+$/.test(l) && !l.includes('-->'));
      if (lines.length >= 1) {
        const en = lines[0];
        const zh = lines.length >= 2 ? lines[1] : '';
        out.push({ en, zh });
      }
      if (out.length >= limit) break;
    }
  }
  return out;
}

function genericOgHtml({ origin, path, title, description }) {
  const url = origin + path;
  return `<!DOCTYPE html>
<html lang="zh-Hant">
<head>
  <meta charset="UTF-8">
  <title>${escapeHtml(title)}</title>
  <meta name="description" content="${escapeHtml(description)}">
  <link rel="canonical" href="${escapeHtml(url)}">
  <meta property="og:type" content="website">
  <meta property="og:site_name" content="ELP 英文日報">
  <meta property="og:title" content="${escapeHtml(title)}">
  <meta property="og:description" content="${escapeHtml(description)}">
  <meta property="og:url" content="${escapeHtml(url)}">
  <meta name="twitter:card" content="summary">
  <meta name="twitter:title" content="${escapeHtml(title)}">
  <meta name="twitter:description" content="${escapeHtml(description)}">
</head>
<body style="font-family:-apple-system,BlinkMacSystemFont,'Noto Sans TC',sans-serif;background:#FAF8F4;color:#1A1A1A;padding:40px 20px;">
  <main style="max-width:680px;margin:0 auto;">
    <h1 style="font-family:Georgia,serif;">${escapeHtml(title)}</h1>
    <p>${escapeHtml(description)}</p>
    <p><a href="${escapeHtml(origin + '/today')}" style="color:#B84A2E;font-weight:600;">開啟 ELP 英文日報 →</a></p>
  </main>
</body>
</html>`;
}

function originalSeoHtml({ origin, row, path, isSeoPage }) {
  const title = typeof row.feature?.title === 'string' && row.feature.title.trim()
    ? row.feature.title.trim()
    : (typeof row.name === 'string' ? row.name.trim() : 'ELP 原創情境 Podcast');
  const subtitleZh = typeof row.feature?.zh === 'string' ? row.feature.zh.trim() : '';
  const description = subtitleZh
    ? `${subtitleZh} · ELP 原創雙語情境 Podcast，免登入即可直接盲聽與查字。`
    : 'ELP 原創雙語情境 Podcast，免登入即可直接盲聽與逐句查字。';
  const url = origin + path;
  const playUrl = `${origin}/podcast/${encodeURIComponent(row.materialId)}?ref=${isSeoPage ? 'seo' : 'og'}`;
  const highlights = extractBilingualHighlights(row.srt, row.notes, 6);
  const ldJson = JSON.stringify({
    '@context': 'https://schema.org',
    '@type': 'PodcastEpisode',
    name: title,
    description,
    url: `${origin}/seo/podcast/${encodeURIComponent(row.materialId)}`,
    inLanguage: ['en', 'zh-Hant'],
    partOfSeries: {
      '@type': 'PodcastSeries',
      name: 'ELP 英文日報原創情境 Podcast',
      url: origin,
    },
  }).replaceAll('<', '\\u003c');
  const itemsHtml = highlights
    .map(
      (h) => `<li style="margin-bottom:14px;padding-bottom:12px;border-bottom:1px solid #D8D2C6;">
        <div style="font-family:Georgia,serif;font-size:19px;font-weight:600;">${escapeHtml(h.en)}</div>
        ${h.zh ? `<div style="color:#5A554E;margin-top:4px;">${escapeHtml(h.zh)}</div>` : ''}
      </li>`,
    )
    .join('\n');

  return `<!DOCTYPE html>
<html lang="zh-Hant">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <title>${escapeHtml(title)} · ELP 原創雙語 Podcast</title>
  <meta name="description" content="${escapeHtml(description)}">
  <link rel="canonical" href="${escapeHtml(origin + '/seo/podcast/' + encodeURIComponent(row.materialId))}">
  <meta property="og:type" content="article">
  <meta property="og:site_name" content="ELP 英文日報">
  <meta property="og:title" content="${escapeHtml(title)} · 30 秒免登入盲聽挑戰">
  <meta property="og:description" content="${escapeHtml(description)}">
  <meta property="og:url" content="${escapeHtml(url)}">
  <meta name="twitter:card" content="summary">
  <meta name="twitter:title" content="${escapeHtml(title)}">
  <meta name="twitter:description" content="${escapeHtml(description)}">
  <script type="application/ld+json">${ldJson}</script>
</head>
<body style="margin:0;font-family:-apple-system,BlinkMacSystemFont,'Noto Sans TC',sans-serif;background:#FAF8F4;color:#1A1A1A;line-height:1.65;">
  <main style="max-width:740px;margin:0 auto;padding:52px 24px 72px;">
    <div style="width:36px;height:3px;background:#B84A2E;margin-bottom:12px;"></div>
    <div style="font-size:12px;letter-spacing:0.14em;color:#B84A2E;font-weight:600;">ELP ORIGINAL　 /　 原創情境雙語片語</div>
    <h1 style="font-family:Georgia,serif;font-size:34px;line-height:1.2;margin:10px 0;">${escapeHtml(title)}</h1>
    <p style="font-size:17px;color:#5A554E;">${escapeHtml(description)}</p>
    <p style="margin:24px 0 32px;">
      <a href="${escapeHtml(playUrl)}" style="display:inline-block;background:#1A1A1A;color:#FAF8F4;text-decoration:none;padding:12px 24px;font-weight:600;">免登入播放原音與盲聽挑戰 →</a>
    </p>
    ${itemsHtml ? `<section><h2 style="font-family:Georgia,serif;font-size:22px;">本集雙語片語與重點句</h2><ul style="list-style:none;padding:0;margin:16px 0 0;">${itemsHtml}</ul></section>` : ''}
  </main>
</body>
</html>`;
}

/**
 * Dynamic OG preview & Google-indexable SEO proxy strictly restricted to
 * verified 100% ELP original synthetic podcasts. Third-party news never leaks
 * subtitles, cover images, or audio metadata through this endpoint.
 */
function createPublicOgProxy({
  db,
  bucket,
  clock = Date.now,
  canonicalOrigin = 'https://elp.kuroneki.uk',
}) {
  const loadIndex = createIndexLoader({ db, bucket });
  const origin = canonicalOrigin.replace(/\/+$/, '');

  async function findVerifiedOriginal(materialId) {
    if (!idPattern.test(materialId)) return null;
    const issue = await loadIndex();
    const row = issue.rows.find((r) => r.materialId === materialId && isPublicOriginal(r));
    if (!row) return null;
    const snaps = await db.getAll(...sourceRefs(db, row));
    return authorized(row, snaps) ? row : null;
  }

  async function listVerifiedOriginals() {
    const issue = await loadIndex();
    const candidates = issue.rows.filter(isPublicOriginal);
    if (!candidates.length) return [];
    const snaps = await db.getAll(...candidates.flatMap((row) => sourceRefs(db, row)));
    return candidates.filter((row, i) => authorized(row, snaps.slice(i * 3, i * 3 + 3)));
  }

  return async (req, res) => {
    const rawPath = (req.path || '/').split('?')[0];
    const parts = rawPath.split('/').filter(Boolean);
    const ua =
      (typeof req.get === 'function' ? req.get('user-agent') : null) ||
      req.headers?.['user-agent'] ||
      '';
    const rawUrl = typeof req.originalUrl === 'string' ? req.originalUrl : '';
    const queryIdx = rawUrl.indexOf('?');
    const querySuffix = queryIdx >= 0 ? rawUrl.slice(queryIdx) : '';

    try {
      if (rawPath === '/sitemap-originals.xml') {
        const originals = await listVerifiedOriginals();
        const today = new Date(clock()).toISOString().slice(0, 10);
        const urls = [
          `${origin}/welcome`,
          `${origin}/privacy`,
          `${origin}/terms`,
          ...originals.map((r) => `${origin}/seo/podcast/${encodeURIComponent(r.materialId)}`),
        ];
        const xml = `<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n${urls
          .map((u) => `  <url><loc>${escapeHtml(u)}</loc><lastmod>${today}</lastmod></url>`)
          .join('\n')}\n</urlset>`;
        res.status(200).set('Content-Type', 'application/xml; charset=utf-8').set('Cache-Control', 'public, max-age=300').send(xml);
        return;
      }

      if (parts.length === 3 && parts[0] === 's' &&
          (parts[1] === 'podcast' || parts[1] === 'challenge' || parts[1] === 'news') &&
          idPattern.test(parts[2])) {
        const kind = parts[1];
        const materialId = parts[2];
        if (!isSocialCrawler(ua)) {
          res.status(302)
            .set('Vary', 'User-Agent')
            .set('Cache-Control', 'private, no-store')
            .set('Location', `/${kind}/${encodeURIComponent(materialId)}${querySuffix}`)
            .send('');
          return;
        }
        if (kind === 'podcast' || kind === 'challenge') {
          const row = await findVerifiedOriginal(materialId);
          if (row) {
            res.status(200)
              .set('Vary', 'User-Agent')
              .set('Content-Type', 'text/html; charset=utf-8')
              .set('Cache-Control', 'private, no-store')
              .send(
                originalSeoHtml({ origin, row, path: `/${kind}/${materialId}`, isSeoPage: false }),
              );
            return;
          }
        }
        res.status(200)
          .set('Vary', 'User-Agent')
          .set('Cache-Control', 'private, no-store')
          .set('X-Robots-Tag', 'noindex, nofollow')
          .set('Content-Type', 'text/html; charset=utf-8')
          .send(
            genericOgHtml({
              origin,
              path: '/today',
              title: kind === 'news'
                ? 'ELP 英文日報 · 登入免費聽今日新聞'
                : 'ELP 英文日報 · 每天通勤 5 分鐘',
              description: '免登入試聽 ELP 原創雙語情境 Podcast，登入解鎖每日完整新聞精聽。',
            }),
          );
        return;
      }

      if (parts.length === 3 && parts[0] === 'seo' && parts[1] === 'podcast') {
        const row = await findVerifiedOriginal(parts[2]);
        if (!row) {
          res.status(404).set('X-Robots-Tag', 'noindex, nofollow').set('Content-Type', 'text/html; charset=utf-8').send(
            genericOgHtml({
              origin,
              path: '/today',
              title: '找不到這集原創節目 · ELP 英文日報',
              description: '此頁面僅公開 ELP 100% 原創合成情境 Podcast。',
            }),
          );
          return;
        }
        res.status(200).set('Content-Type', 'text/html; charset=utf-8').set('Cache-Control', 'public, max-age=300').send(
          originalSeoHtml({ origin, row, path: rawPath, isSeoPage: true }),
        );
        return;
      }

      if (parts.length === 2 && (parts[0] === 'podcast' || parts[0] === 'challenge')) {
        const row = await findVerifiedOriginal(parts[1]);
        if (row) {
          res.status(200).set('Content-Type', 'text/html; charset=utf-8').set('Cache-Control', 'public, max-age=180').send(
            originalSeoHtml({ origin, row, path: rawPath, isSeoPage: false }),
          );
          return;
        }
        res.status(200).set('X-Robots-Tag', 'noindex, nofollow').set('Content-Type', 'text/html; charset=utf-8').send(
          genericOgHtml({
            origin,
            path: '/today',
            title: 'ELP 英文日報 · 每天通勤 5 分鐘',
            description: '免登入試聽 ELP 原創雙語情境 Podcast，登入解鎖每日完整新聞精聽。',
          }),
        );
        return;
      }

      if (parts.length === 2 && parts[0] === 'news') {
        res.status(200).set('X-Robots-Tag', 'noindex, nofollow').set('Content-Type', 'text/html; charset=utf-8').send(
          genericOgHtml({
            origin,
            path: '/today',
            title: 'ELP 英文日報 · 登入免費聽今日新聞',
            description: '最順手、零廢話的 5 分鐘通勤英文日報。登入後解鎖完整雙語精聽與逐字查詢。',
          }),
        );
        return;
      }

      res.status(200).set('Content-Type', 'text/html; charset=utf-8').send(
        genericOgHtml({
          origin,
          path: '/',
          title: 'ELP 英文日報 · 每天通勤 5 分鐘',
          description: '最順手、零廢話的 5 分鐘通勤英文日報。打開就聽、逐句精聽、點字秒懂、零廣告干擾。',
        }),
      );
    } catch (_) {
      res.status(503).set('Content-Type', 'text/plain; charset=utf-8').send('Temporarily unavailable.');
    }
  };
}

module.exports = {
  createPublicOgProxy,
  extractBilingualHighlights,
  escapeHtml,
  isSocialCrawler,
};

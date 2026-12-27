'use strict';

const { isPublicOriginal, buildTeaser } = require('../newsroom/shared-newsroom.cjs');
const { escapeHtml, extractBilingualHighlights } = require('./public-og-proxy.cjs');

const taipeiOffsetMs = 8 * 3600 * 1000;

/**
 * Pure digest composer for the opt-in Daily 5-Minute Commuter Email Digest.
 * Strictly includes only metadata teasers (title/category/WPM) for news and
 * one bilingual phrase strictly from a verified 100% original synthetic podcast.
 */
function composeDailyDigest({
  rows,
  canonicalOrigin = 'https://elp.kuroneki.uk',
  now = Date.now(),
}) {
  const origin = canonicalOrigin.replace(/\/+$/, '');
  const list = Array.isArray(rows) ? rows : [];
  const dateTaipei = new Date(now + taipeiOffsetMs).toISOString().slice(0, 10);
  const original = list.find(isPublicOriginal) || null;
  const newsTeasers = list
    .filter((r) => !isPublicOriginal(r))
    .slice(0, 3)
    .map(buildTeaser);

  const todayUrl = `${origin}/today?ref=digest`;
  const podcastUrl = original
    ? `${origin}/podcast/${encodeURIComponent(original.materialId)}?ref=digest`
    : todayUrl;
  const phrase = original
    ? extractBilingualHighlights(original.srt, original.notes, 1)[0] || null
    : null;
  const originalTitle = original
    ? (typeof original.feature?.title === 'string' && original.feature.title.trim()
      ? original.feature.title.trim()
      : 'ELP 原創情境 Podcast')
    : null;

  const subject = originalTitle
    ? `[ELP 英文日報 ${dateTaipei}] 今日 5 分鐘：${originalTitle}`
    : `[ELP 英文日報 ${dateTaipei}] 今日 5 分鐘通勤精聽已就緒`;

  const textLines = [
    `ELP 英文日報 · ${dateTaipei}`,
    '',
    ...(originalTitle
      ? [`🎧 今日原創情境 Podcast：${originalTitle}`, `立即試聽：${podcastUrl}`, '']
      : []),
    ...(phrase
      ? [`今日第一句：${phrase.en}`, ...(phrase.zh ? [phrase.zh] : []), '']
      : []),
    ...(newsTeasers.length
      ? [
          '📰 今日新聞精選（登入免費聽）：',
          ...newsTeasers.map((t) => `- ${t.title}${t.wpm ? `（約 ${t.wpm} 字/分）` : ''}`),
          '',
        ]
      : []),
    `開啟今日日報：${todayUrl}`,
    `關閉電子報：${origin}/today?ref=digest_settings`,
  ];

  const newsHtml = newsTeasers
    .map(
      (t) => `<li style="margin-bottom:8px;">
        <strong>${escapeHtml(t.title)}</strong>
        ${t.category ? `<span style="color:#5A554E;"> · ${escapeHtml(t.category)}</span>` : ''}
        ${t.wpm ? `<span style="color:#5A554E;"> · 約 ${escapeHtml(t.wpm)} 字／分</span>` : ''}
      </li>`,
    )
    .join('\n');

  const htmlBody = `<!DOCTYPE html>
<html lang="zh-Hant">
<body style="margin:0;padding:24px;background:#FAF8F4;color:#1A1A1A;font-family:-apple-system,BlinkMacSystemFont,'Noto Sans TC',sans-serif;line-height:1.65;">
  <div style="max-width:560px;margin:0 auto;background:#FFFFFF;border:1px solid #D8D2C6;padding:28px;">
    <div style="width:32px;height:3px;background:#B84A2E;margin-bottom:10px;"></div>
    <div style="font-size:11px;letter-spacing:0.14em;color:#B84A2E;font-weight:600;">ELP DAILY BRIEFING · ${escapeHtml(dateTaipei)}</div>
    <h1 style="font-family:Georgia,serif;font-size:24px;margin:10px 0 16px;">今日 5 分鐘通勤日報已準備好</h1>
    ${originalTitle ? `<p><strong>🎧 原創情境 Podcast：</strong>${escapeHtml(originalTitle)}</p>` : ''}
    ${phrase ? `<blockquote style="margin:14px 0;padding:12px 16px;background:#FAF8F4;border-left:3px solid #B84A2E;"><div style="font-family:Georgia,serif;font-size:17px;">${escapeHtml(phrase.en)}</div>${phrase.zh ? `<div style="color:#5A554E;margin-top:4px;">${escapeHtml(phrase.zh)}</div>` : ''}</blockquote>` : ''}
    <p style="margin:20px 0;"><a href="${escapeHtml(podcastUrl)}" style="display:inline-block;background:#1A1A1A;color:#FAF8F4;text-decoration:none;padding:11px 20px;font-weight:600;">一鍵開啟今日第一句 →</a></p>
    ${newsHtml ? `<h2 style="font-family:Georgia,serif;font-size:17px;margin-top:24px;">今日新聞預告（登入免費聽）</h2><ul style="padding-left:18px;margin:8px 0 0;">${newsHtml}</ul>` : ''}
    <p style="margin-top:28px;font-size:12px;color:#5A554E;">您已開啟每日 5 分鐘通勤電子報，隨時可至「我的」頁面關閉。</p>
  </div>
</body>
</html>`;

  return {
    dateTaipei,
    subject,
    textBody: textLines.join('\n'),
    htmlBody,
    podcastUrl,
    todayUrl,
    itemCount: (original ? 1 : 0) + newsTeasers.length,
  };
}

module.exports = { composeDailyDigest };

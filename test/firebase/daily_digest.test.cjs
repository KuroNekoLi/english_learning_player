'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { composeDailyDigest } = require('../../firebase-functions/src/growth/daily-digest-preview.cjs');

test('composeDailyDigest escapes HTML, uses ref=digest links, and never leaks news transcripts', () => {
  const result = composeDailyDigest({
    now: Date.parse('2026-12-26T00:00:00Z'),
    rows: [
      {
        materialId: 'orig_daily_99',
        kind: 'podcast',
        analysis: { version: 1, voice: 'synthetic', pace: { wpm: 140 } },
        feature: { title: 'Morning <Coffee> Deal', section: '職場' },
        notes: [{ term: 'touch base', meaning: '簡單聯繫' }],
        srt: '1\n00:00:00,000 --> 00:00:02,000\nLet us touch base.\n我們再簡單聯繫。\n',
      },
      {
        materialId: 'bbc_123',
        kind: 'news',
        analysis: { version: 1, voice: 'authentic', pace: { wpm: 168 } },
        feature: { title: 'Market Outlook', section: '財經' },
        srt: 'SECRET_NEWS_FULL_TRANSCRIPT_MUST_NOT_APPEAR',
      },
    ],
  });

  assert.equal(result.dateTaipei, '2026-12-26');
  assert.equal(result.itemCount, 2);
  assert.equal(result.podcastUrl, 'https://elp.kuroneki.uk/podcast/orig_daily_99?ref=digest');
  assert.equal(result.todayUrl, 'https://elp.kuroneki.uk/today?ref=digest');
  assert.match(result.subject, /Morning <Coffee> Deal/);
  assert.match(result.htmlBody, /Morning &lt;Coffee&gt; Deal/);
  assert.match(result.htmlBody, /touch base/);
  assert.equal(result.htmlBody.includes('SECRET_NEWS_FULL_TRANSCRIPT_MUST_NOT_APPEAR'), false);
  assert.equal(result.textBody.includes('SECRET_NEWS_FULL_TRANSCRIPT_MUST_NOT_APPEAR'), false);
});

'use strict';
const { previewCatalogRetention, applyCatalogRetention } = require('./sync-retention.cjs');
const { runWordBankRetention } = require('./word-bank-retention.cjs');

// One bounded batch per invocation. Never use blanket TTL or delete receipts.
async function runRetentionPreview({ db, FieldValue, mode, uid, nowMs = Date.now(), logger = console }) {
  if (mode === 'off') return { status: 'disabled' };
  if (!['preview', 'apply'].includes(mode)) throw new Error('Unsupported retention mode.');
  if (typeof uid !== 'string' || !/^[A-Za-z0-9_-]{1,128}$/.test(uid)) {
    throw new Error('Retention requires an explicitly configured owner.');
  }
  const plan = await previewCatalogRetention({ db, uid, nowMs });
  const summary = { status: 'preview', epoch: plan.epoch, catalogRevision: plan.catalogRevision,
    progressRevision: plan.progressRevision, candidateCount: plan.candidateCount,
    planHash: plan.planHash, blocked: plan.blocked, progressParity: plan.progressParity, protected: plan.protected };
  logger.info('ELP_SYNC_RETENTION_PREVIEW', summary);
  if (mode === 'preview') return summary;
  if (plan.blocked) return { ...summary, status: 'blocked' };
  if (!plan.candidateCount) return { ...summary, status: 'no_candidates', deletedCount: 0 };
  // The explicit apply setting authorizes only this retention policy. The
  // transaction independently rechecks the exact plan and current parity.
  const result = await applyCatalogRetention({ db, FieldValue, uid, nowMs, expectedPlanHash: plan.planHash });
  const applied = { ...summary, ...result, status: 'applied' };
  logger.info('ELP_SYNC_RETENTION_APPLIED', applied);
  return applied;
}
// Reuse the existing scheduler, with independent opt-in and failure isolation.
async function runScheduledRetention({wordBankMode='off', ...options}) {
  const results = await Promise.allSettled([
    runRetentionPreview(options),
    runWordBankRetention({...options, mode:wordBankMode}),
  ]);
  if (results.some(r=>r.status==='rejected')) {
    // No user data or raw error payloads in scheduled logs.
    (options.logger??console).error('ELP_SYNC_RETENTION_FAILED', {
      catalog:results[0].status,wordBank:results[1].status,
    });
    throw new Error('One or more retention scopes failed.');
  }
  return {catalog:results[0].value,wordBank:results[1].value};
}
module.exports = { runRetentionPreview, runScheduledRetention };

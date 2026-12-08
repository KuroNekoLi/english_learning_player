# ELP Firebase Cleanup V2 — Phase 2–4 handoff

更新日期：2026-12-08

## Phase 1 — Production residue

- Firestore Phase 1 deletion was previously verified at Catalog revision 896: 318 active materials remained and missing Storage references were 0.
- Four old subtitle/Learning objects remain pending deletion. Their 431,859-byte backup files were re-hashed on Windows; all four file sizes and SHA-256 values match the backup manifest.
- The manifest contains pre-cleanup Firestore records at revision 885. It is backup evidence, not proof of current references or object generations.
- Production Storage deletion is still blocked. No alternate CLI/Admin deletion was attempted. A supported approval/action path and fresh live generation/reference checks are required before a generation-preconditioned delete.

## Phase 2 — Standalone subtitle deduplication

Keep every standaloneSubtitleFiles/{fileId} identity, relative path, folder binding and unmatched source. Do not collapse logical files into subtitle-track documents.

A safe migration needs a dual-path manifest:

1. Keep the existing storagePath and schemaVersion: 1 contract intact for older clients. Old clients require subtitles/standalone-{fileId}/{sha256}.
2. Add an optional contentAddressedPath pointing to users/{uid}/subtitleBlobs/{sha256}. New clients validate and prefer it, then fall back to the legacy path. Old clients ignore the optional field.
3. During rollout, write both locations. Backfill each unique SHA once, verify bytes and metadata, then transactionally add the optional path to every matching standalone and active subtitle-track manifest.
4. Preserve the five currently unmatched files. Keep legacy bytes until all supported clients can read the shared path and no Firestore manifest refers to a legacy object; only then can Phase 4 evaluate old paths.

This phase is not implemented yet. Changing the existing path or schema directly would break installed clients and the current Firestore/Storage Rules.

## Phase 3 — Sync retention and cursor recovery

- firebase_sync_runtime.dart now falls back to the account catalog snapshot when the V2 delta feed has an empty, discontinuous, or incomplete page. It accepts the recovery only when snapshot epoch matches Sync State and snapshot high-water is at least the observed catalog revision; otherwise it fails closed with sync_v2_snapshot_stale.
- Dart/Flutter tooling was not available through the Windows CodePilot terminal, so this runtime change still needs formatter, analyzer and targeted Flutter tests.
- No TTL or receipt deletion was added. Catalog receipts have no timestamp; progress receipts are idempotency records, while stream high-water has limited protection. Retention requires tested replay, epoch-reset and idempotency behavior before any expiry policy.

## Phase 4 — Storage GC

- firebase-functions/storage-gc-dry-run.cjs inventories only the requested owner's subtitles/ and learning/ objects, compares current references from material/media manifests plus subtitleTracks, standaloneSubtitleFiles and learningDocuments, and lists unreferenced objects older than 90 days. The minimum supported age is 30 days.
- The tool has no write/delete path. A candidate is only a review lead, not deletion eligibility: tombstones, publication/identity state, maintenance leases, a verified backup and live object generation must also be checked before any future executor is enabled.
- Dry-run tests cover active references, age filtering, owner scope and minimum grace period. No production scan or deletion was run.

## Current validation

- node --test firebase-functions/storage-gc-dry-run.test.cjs: 2 passed.
- git diff --check: passed.
- Flutter/Dart analysis and runtime tests: blocked because the Windows terminal could not start flutter or dart.
- No commit, push, Firebase deployment or production write was performed.


## 2026-12-08 Phase 3 continuation — WP-33

### Phase 1 final production readback
- Owner manually removed the four backed-up Storage objects. Read-only Admin verification: Catalog revision 898, 318 active materials, 318 material docs / assets / identity docs, 1,265 live user-prefix Storage objects, zero remaining targets, zero missing paths, zero unreferenced paths in that prefix. No new production writes were performed.
- Phase 2 standalone subtitle deduplication remains deferred, not confused with Phase 1 cleanup.

### Phase 3 implemented
- Catalog transport distinguishes valid sequence discontinuities from malformed payloads. Runtime performs verified snapshot recovery for missing/partial pages and sequence gaps; epoch reset uses the same guarded path. A snapshot older than observed state or with mismatched epoch is rejected.
- sync-retention.cjs adds an owner-scoped read-only preview and an unexposed transactional compaction core. Catalog journal prefix: older than 30 days, retain at least 100 newest sequence positions, max 200 records per plan. Recheck plan hash and snapshot/state revision consistency; atomically update shared epoch in catalog/progress/state with the prefix removal. A zero-candidate plan does not write. No automatic schedule, public callable or CLI apply path has been activated.
- Keep legacy journals, catalog/progress receipts, tombstones, LibraryChange records, canonical progress, materials, identities, and learning data untouched. Receipt expiration and legacy cursor recovery still require independent replay/compatibility evidence; tombstones still protect against resurrection. Do not enable indiscriminate Firestore TTL.
- Production dry-run: epoch 2, catalog revision 898, progress revision 0, 898 V2 catalog events and 898 catalog receipts, zero eligible catalog events, 2,189 legacy events with zero over 30 days, 1,097 progress receipts with zero over 30 days. No production compaction or epoch rollover executed.
- QA on Mac isolated detached worktree at base 4a24af2 (main checkout untouched): targeted Dart format/analyze, 15 Flutter tests passed (including gap recovery, stale snapshot rejection, epoch rollover and local progress outbox preservation); architecture gate PASS_WITH_WARNINGS, zero blockers; runtime class and method growth reviewed, no new dependency cycles/layer candidates. Formatted three Dart files transferred to Windows and SHA-256 matched Mac verification. Node tests: 23/23 (retention, storage GC, catalog projector, sparse progress and legacy writer). Git diff --check passed.
- Remaining before production activation: real Firestore Emulator transaction/concurrency test for compaction, decide supported admin/scheduled entrypoint, client rollout verification, separate receipt/legacy/tombstone lifecycle. Do not deploy an unconnected module as a complete feature, or change Mac's separate uncommitted Firebase admin functions. No commit/push/deployment yet.

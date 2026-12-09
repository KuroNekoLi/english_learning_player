# WP-37 Windows Recovery

Base: origin/main 6471e47. Branch: feat/wp37-windows-recovery.
The original Mac commits 1aaa6c4, b7a9f27, dd7d048, 6d17533 and CodePilot 29cd8c9 are not available on this checkout. This is a functional reconstruction, not identical Git history. Do not assume the Mac test evidence transfers.

## Recovery 1 — core

- Reconstructed sync-v3-domain.cjs, sync-v3-catalog-partitions.cjs, sync-v3-catalog.cjs, sync-v3-progress.cjs, sync-v3-word-bank.cjs.
- Separate catalog/progress/wordBank state, receipt-first transaction, SDK max attempts 3, authoritative source reread, deterministic SHA256 partition routing, safe size bounds, atomic event/snapshot/marker/state/receipt.
- Existing Functions entrypoints are unchanged: no V3 activation or production change. No source data deleted. No claim of contention elimination or billing improvement from mock tests.
- Node syntax and five new contract tests plus existing V2 regressions: 28 passed, 1 skipped (real Firestore concurrency). Mock transaction tests do not prove SDK or Eventarc behavior.
- Java and Firebase CLI were not found on Windows PATH; confirm available installed tooling before installing. Node 22.23.3, Flutter 3.47.8 available.
- Existing Windows main is dirty and other release worktree is unrelated; leave both unchanged.
- User waived real Flutter + Auth Emulator E2E only. Other release gates remain.

## Remaining recovery

1. Durable publication inbox/routes and CodePilot atomic producer + readback; rebuild real backend integration tests.
2. Explorer CRUD, independent retention, immutable word baseline, reconciliation, bounded source recovery, backfill and rules.
3. Flutter independent SQLite cursors, full entity deltas, deferred progress, word recovery and runtime wiring; repeat local tests.
4. Sites Explorer integration (Mac source currently unavailable), resumable migration, verified backup/writer freeze/parity/activation gate, actual trigger delivery, full CI and production acceptance.
5. Push recovery branches when authorized. Never deploy incomplete V3 or merge with the dirty checkout. If original Mac commits later become accessible, compare functional diffs; do not cherry-pick blindly.

## Recovery 2 — Publisher & Backend Maintenance

Reconstructed durable publication inbox and exact source-version routes; lease 120 seconds, logical retry cap 5, SDK transaction cap 3. The same receipt recovers a lost projection response. Ordinary source failures use a failure receipt and lease-based recovery. Terminal errors remain visible for explicit CAS requeue. Route-read transport failure still relies on platform delivery retry. A stale worker can race with lease expiry; the receipt prevents duplicate projection, and FAILED requires reviewed recovery if a late commit succeeds. No general claim of zero contention.

Catalog/Progress/Word Bank retention is domain-local, 30 days, minimum tail 100, page 200. Atomic floor update and contiguous prefix deletion only after baseline coverage checks. Word Bank immutable baseline is built from existing baseline + at most 200 events, verifies digest/readback and switches pointer via CAS. Old and abandoned chunk GC remains a release gate. Progress reconciliation accepts explicit <=80 IDs and a matching reviewed planHash; derived writes only. Backfill is pure and inactive, not a complete freeze/capture/activation tool.

Explorer library/file callables have V3 paths selected by useV3, atomic canonical and projection writes, pending source/hierarchy protection, destructive operation expectedGeneration plus expectedRevision. V2 remains default. Folder deletion checks bounded canonical placement references. The Sites UI must send generation for V3 destructive operations. Security Rules expose only V3 read contracts to owner/reader, never allow client writes to derived data/queues. Staging known paths still readable by authorized account; manifest and readiness are client gates. Migration write freeze and V2 retirement still pending.

ELP_SYNC_PROTOCOL_VERSION defaults to 2; V3 selects its own source handlers and disables V2/legacy journal writes, schedules independent retention and five-minute recovery. CodePilot separate Windows branch feat/wp37-publication-inbox-windows based on 8bc90e8 reconstructs producer routes + inbox in final canonical atomic commit, route CAS, active manifest/state preflight, completed inbox + partition readback. COORDINATOR_ELP_SYNC_PROTOCOL defaults to 2. Legacy direct publisher must be retired or fenced at cutover. No deployment, production reads/writes, or data migration executed.

### Verification on Windows

- Reused Android Studio JBR OpenJDK 25.0.3, existing Firebase CLI 15.38.1 and CodePilot FFmpeg 9.0.2. No global installation or PATH change.
- Node core + V2 regression: 40 PASS, 1 SKIP (separate historical V2 concurrency test not running under emulator in this command).
- Real Firestore Emulator demo-elp-wp37: 1/1 PASS, direct handlers and real SDK transactions, same-commit route timestamps, independent later source edit, inbox, Explorer helper, progress recovery/reconciliation, immutable word baseline, retention floor. Not actual Functions trigger delivery; not full CodePilot publisher to Firebase/Storage E2E.
- Firestore/Storage Rules full suite: 21/21 PASS including V3 owner/reader read and server-only internal documents.
- CodePilot TypeScript build and bbc-firebase-sync.test.ts: 11/11 PASS after using installed FFmpeg path. New V3 producer/readback tests use stub; full V3 publishBbcArtifacts E2E still pending.
- User waived Flutter + Auth Emulator E2E, not other release gates. Full CI/secret scan, live Functions delivery, full V3 Explorer callable paths, concurrent producer/source workloads, actual cost benchmark, Sites integration, Flutter reconstruction and production migration/readback remain. Do not use previous Mac PASS claims as Windows evidence.

## Recovery 3 — Flutter Client Integration

Reconstructed the original Mac client functionality against Windows backend commit 1386159, not identical Git history. Explicit ELP_SYNC_V3 compile-time flag defaults to false; V3 uses manifest readiness and independent domain cursors, not V2 fallback. Reused existing Firebase journal request/authentication implementation via owner-scoped bounded query helper, rather than introducing new credential handling. The initial proposed direct transport write was rejected by the MCP credential scanner and was not applied.

SQLite schema 32 adds domain cursor (project/local account/cloud owner/domain), deferred progress and word recovery candidates. Cursor CAS and projection changes commit in the same SQLite transaction. Catalog bootstrap validates routed partitions and combined hierarchy, applies complete entity replacement and sidecar removal, preserves local audio/learning and pending library edits. Progress events arriving before local materials persist as deferred data and drain locally in bounded batches. Word baseline SHA256 canonical digest and contiguous tail are verified; absent acknowledged rows are removed locally only after catch-up and a version/payload fence. No remote source deletion.

V3 coordinator performs one manifest and three state reads on an idle catalog pass; no snapshot/delta query at identical revisions. At most 100 events/page and four pages/domain/pass; gap/floor/generation recovery is domain-local. Same-generation downgrade/stale baseline fails closed. Existing canonical outbox behavior is retained; V3 disables legacy full Word Bank pulls through the runtime selector, while local queued publications still work. The production writer-freeze/cutover gate remains necessary.

### Windows evidence

- Existing isolated Flutter 3.50.1 SDK (bundled Dart 3.14.0), offline pub get succeeded. Default Flutter 3.47.8/Dart 3.13.7 cannot satisfy project ^3.14.0; pubspec and global SDK unchanged.
- Flutter analyze 10 specified source/test targets: No issues found.
- Six groups: sync_v3_coordinator, account_snapshot_bootstrap, sqlite_sync_delta_store, word_bank_repository, firebase_sync_state_transport, progress_sync: 70/70 PASS.
- Additional firebase_sync_delta_runtime regression: 14/14 PASS. Total 84/84 across the seven selected suites. Not full repository CI or platform build.
- Initial three progress tests reproduced the previous Mac fixture defect: identical byte streams deduplicated into one material ID; use distinct fixture bytes per sourceKey, no production dedup change.
- Real SQLite rollback, cursor CAS, account isolation, independent generation/gap/floor, 550-event bounded tail, deferred progress, pending local library edit, word recovery and mock REST query/partition/digest covered. Auth Emulator E2E expressly waived by user. No new credentials, no live Firebase queries, no production mutations.
- Remaining: Sites Explorer actual source integration (Mac dataless checkout unavailable), resumable migration/backup/freeze/parity/cutover, actual Functions trigger delivery and full CodePilot publisher V3 E2E, old baseline GC, broader offline ACK/delete-recreate/stale baseline race coverage, multi-platform builds and real cost acceptance. Existing V2 remains active.

## Phase 3.2 — Sites integration and migration preparation

Windows recovered actual Sites source at 2026-12-08/new-chat/work/elp-site-checkout, clean main 672f8ff. Isolated worktree elp-site-wp37, branch feat/wp37-sites-v3. No Git remote configured in that checkout; no live publish. NEXT_PUBLIC_ELP_SYNC_PROTOCOL=3 selects V3; V2 remains default. Manifest/catalog state listeners plus server-only coherent partition bootstrap, bounded document-ID deltas, fallback on gap, strict generation/sequence checks, account lifecycle and mutation fence. V3 event feed scoped to generation; destructive library calls include expectedGeneration and expectedRevision. Explicit storage and library browsing remain as previously implemented. Cross-repo actual backend builder/planner tests 3/3 PASS; TypeScript noEmit PASS; vinext V3 production build PASS (chunk size and route classification warnings). Actual browser sign-in/live SDK listener delivery, production Sites remote sync and UI acceptance not exercised.

Migration preparation is deliberately emulator-only (localhost + demo-elp-wp37). Owner-scoped bounded canonical capture of material parents plus en/zh/current children, libraryChanges, standaloneSubtitleFiles, progress, words and contexts. Source hash includes document version and content. Deterministic plan hash, immutable staging, create-only per batch with equality checks on resume, readback, second source capture and STAGED_VERIFIED marker. No state or manifest activation. Real Firestore emulator integration 2/2 PASS (migration replay + existing V3 backend). No production scans, writes, locks or deletion.

Phase 3.3 gates (not yet met): establish actual source ownership/complete source inventory incl historical or orphan subcollections and validate canonical material identity policy, backup verified/export and rollback plan; drain/fence every writer (mobile clients, direct callable writes, CodePilot/VPS, triggers, retention and admin scripts); capture authoritative frozen source and compare V2/canonical/V3 parity, including sidecars/progress/word contexts and references; revalidate reviewed plan hash and all staging digests; implement reviewed atomic state+manifest activation transaction and deployment order, deny stale clients and keep V2 readonly rollback artifacts; confirm real Functions trigger delivery/Publisher E2E and old word baseline GC before releasing freeze. The two capture hashes in rehearsal do not prove production writer freeze. Generation uniqueness, backup and migration control authority are production release gates. No activation entrypoint exists in this phase.

## Phase 3.3 — Cutover rehearsal and production preflight (not released)

At phase start, the worktree had existing uncommitted migration rehearsal/freeze rules source and tests. Reviewed and reused those changes; added actual Functions trigger test and hardened finishRehearsal to validate plan hash, control/marker/manifest identity and identical state/manifest updateTime. Rejects ABA where revision advances and is then reset. No production activation entrypoint is introduced.

Rehearsal backup contains synthetic canonical projection sources and selected V2 pointers; not a full Firestore or Storage backup. Local-only guard requires demo-elp-wp37 and loopback Firestore emulator. Atomic activation reads all staged docs within bounded transaction (<=200 docs and <=8 MiB payload estimate) before creating all three ready states and ACTIVE manifest. Rollback before release disables state readiness and manifest without deleting source or V2. Temporary freeze rules deny client writes; admin SDK, IAM, signed uploads and callable servers are not fenced by these rules. Rehearsal control marker is not production freeze proof.

Windows verified:
- Firestore/Storage emulator suite (cutover rehearsal, freeze rules, migration preparation, backend integration): final 7/7 PASS, including tampered staging, atomic timestamps, source change refusal, preserved V2 and canonical, release/rollback fencing, ABA revision reset rejection and owner-read/client-write policy.
- Actual Functions/Firestore/Storage/Auth emulators with synthetic documents, ELP_SYNC_PROTOCOL_VERSION=3: 1/1 PASS (14.8s test). Real event delivery from atomic source+route+inbox commit, ordinary source edit, progress and word; no V2 state/catalog written. This is not Flutter Auth E2E, which remains user-waived. Temporary emulator env and dependency junction removed. This test is a local Functions emulator result, not live Eventarc production evidence.
- Firebase CLI functions:list for english-learning-player-auth succeeded (read-only). Google Cloud CLI database describe, function list, scheduler list, backup list all blocked: no active account selected. No production source collection scan, backup, writer freeze, migration, lock, or deployment executed.
- Sites working tree still uncommitted after GIT_SECRET_REVIEW_BLOCKED; no configured NEXT_PUBLIC_ELP_FIREBASE_WEB_CONFIG in current Windows shell. Cause not definitively confirmed. Preserve source and do not bypass Git review or remove working Firebase configuration without verified hosting environment.

Production GO/NO-GO = NO-GO. Required: authenticate Google Cloud CLI via owner-approved flow and verify backup/IAM/scheduler metadata; resolve Sites review with supported review or configuration management and verify deployed settings; publish recovery branches only with explicit authorization; complete full CodePilot publisher V3 E2E, old baseline GC, wider concurrency/cost and release CI; reconcile canonical inventory including historical/orphan subcollections and V2 parity; actually drain/fence all writers (client rules, callable functions, privileged publisher/worker, admin scripts, scheduled maintenance and trigger queues); verify backup and frozen source, then implement controlled production migration entrypoint and activation/rollback with authority and recorded evidence. Current local fixture guards must remain; do not remove them to run against production. No completion claim until production readback.

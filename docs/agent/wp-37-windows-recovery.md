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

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

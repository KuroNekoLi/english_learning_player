# WP-33 Progress Handoff

Branch: `codex/wp-33-incremental-cloud-sync` (not pushed). Worktree contains the pending WP-33.9 migration/final-review documents as of this handoff.

## Completed implementation

- WP-33.0 audit/baseline completed before sync code changes; full catalog Fake REST and SQLite benchmarks at 100/500/1,000/5,000/10,000 recorded.
- WP-33.1 ADR accepted for local/Emulator work: Cloud Functions document trigger journal + cross-platform Firestore REST delta pull + periodic reconciliation. Global revision and Snapshot Listener rejected for documented contention/platform reasons.
- WP-33.2 LocalDatabase v26 scoped delta cursor, inbox and initialization state. Scope includes project/local UID/cloud owner/entity/protocol. Replay, atomic local ACK/cursor update, rollback, ordering and migration tests passed.
- WP-33.3 Functions v2 source document triggers, deterministic duplicate handling, Owner/Reader read-only journal Rules, REST `runQuery`, targeted material catalog upsert/delete, default-off `ELP_SYNC_DELTA_ENABLED`. Emulator Rules/Functions evidence: 25 Node + 5 Flutter tests passed. Runtime delta E2E is still a known gap.
- WP-33.4 Repeated delta hydration by identical key is merged within a pass; playback still hydrates current subtitle/Learning/progress when opening. P1 visible and P2 recent material priority queues are not implemented.
- WP-33.5 Adaptive one-shot queue/reconciliation polling, resume/opt-in/connectivity recovery triggers and bounded retry backoff/jitter. Local Outbox writes are noticed by polling, not immediate DB events.
- WP-33.6 Failure matrix distinguishes design, existing evidence and untested scenarios; full cross-device failure injection remains incomplete.
- WP-33.7 Debug-only aggregate `ELP_SYNC` trace has safe IDs and excludes account/entity/payload data. Full transport/Storage/cache/SQLite/playback instrumentation remains incomplete.
- WP-33.8 Full Flutter suite/build and Emulator validation recorded in `TEST_REPORT.md`. Isolated Runtime Fake now measures no-change at 100–10,000 (3 runs each: fixed 8 journal queries, 0 events, 0 SQLite row changes); it also covers one material create and cursor-safe failed hydration. Other event workloads and Emulator cost proxies remain open.
- WP-33.9 Migration/rollback and final readiness review drafted. Production rollout remains blocked on outstanding evidence and separate user authorization.

## Current validation and limitations

- `npm run test:firebase` previously passed 25 Node Emulator tests + 5 Flutter Emulator tests after WP-33.3. Production Firebase was not touched.
- `flutter build web --no-pub`, `flutter build apk --debug --no-pub`, `flutter build macos --debug --no-pub`, and `flutter build ios --no-codesign --no-pub` all succeeded. Web Wasm dry run reported existing `flutter_tts` JS interop lint; Android/Apple builds emitted plugin migration warnings. No devices were exercised.
- Final `npm run test:firebase` passed 25 Node Rules/Functions/Storage tests and 5 Flutter Emulator transport tests. Emulator used the demo project; no production Firebase writes/deployments occurred.
- Device tests, browser acceptance, audio continuity under sync, 100–10k Emulator benchmark and actual billable reads are not yet verified.
- CodePilot Gateway was reachable but the ELP checkout was not registered/approved in its project registry. Docker-based runner was unavailable because its daemon was not running. Local tools were used for code/tests.

## Next actions

1. Expand Runtime delta coverage to updates, deletes, child-only collections, >100 event pagination, trigger delay and account switch; no-change benchmark and basic material success/failure are covered.
2. Add failure injection for process crash/replay, playback contention and cache/hash mismatch; measure Emulator usage separately.
3. Finish HTTP/Firestore, Storage/cache, retry and SQLite diagnostic counters; measure real playback continuity.
4. Inspect staged diff and commit WP-33.8 benchmark/test report and WP-33.9 migration/final review separately.
5. Leave branch local; no push, production deploy, backfill, or real account write.

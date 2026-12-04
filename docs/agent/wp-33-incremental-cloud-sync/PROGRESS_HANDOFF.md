# WP-33 Progress Handoff

WP-33 incremental sync is implemented; Firestore Rules and eight journal Functions are deployed to `english-learning-player-auth`. The source feature flag defaults on. App release, manual device acceptance and several delta behavior cases remain open.

## Completed implementation

- WP-33.0 audit/baseline completed before sync code changes; full catalog Fake REST and SQLite benchmarks at 100/500/1,000/5,000/10,000 recorded.
- WP-33.1 ADR accepted: Cloud Functions document trigger journal + cross-platform Firestore REST delta pull + periodic reconciliation. Global revision and Snapshot Listener rejected for documented contention/platform reasons.
- WP-33.2 LocalDatabase v27 scoped delta cursor, inbox, initialization and reconciliation state. Scope includes project/local UID/cloud owner/entity/protocol. Replay, atomic local ACK/cursor update, rollback, ordering and migration tests passed.
- WP-33.3 Functions v2 document triggers, deterministic duplicate handling, Owner/Reader read-only journal Rules, REST `runQuery`, targeted material catalog upsert/delete. `ELP_SYNC_DELTA_ENABLED` defaults on in source, with an explicit false override. Production Rules and eight triggers are deployed; Emulator evidence: 25 Node + 5 Flutter tests passed, including authenticated scoped `runQuery`. Full Flutter Runtime→trigger→hydrate production path is still a gap.
- WP-33.4 Repeated delta hydration by identical key is merged within a pass; playback still hydrates current subtitle/Learning/progress when opening. P1 visible and P2 recent material priority queues are not implemented.
- WP-33.5 Adaptive one-shot queue/reconciliation polling, resume/opt-in/connectivity recovery triggers and bounded retry backoff/jitter. Local Outbox writes are noticed by polling, not immediate DB events.
- WP-33.9 adds persistent 24-hour full reconciliation (SQLite v27) between delta polling sessions. Emulator verification covers authenticated REST `runQuery`; production backend is deployed, but no App release has been made.
- WP-33.6 Failure matrix distinguishes design, existing evidence and untested scenarios; full cross-device failure injection remains incomplete.
- WP-33.7 Debug-only `ELP_SYNC_RUN`, `ELP_SYNC_HTTP`, `ELP_SYNC_HTTP_BODY`, and `ELP_SYNC_EVENT` logs associate calls with a run ID/trigger; report Firestore collection/journal scope or Storage object category, pull/push/delete direction, request/response bytes, status and duration; and capture native background audio download progress/failure/cache store. They omit account/entity IDs, paths, payload/subtitle text, auth data and signed URLs. Unit tests cover nested collection classification, journal POST reads and Storage categories; device log completeness still needs manual rebuild validation. Debug logs are local and are not uploaded.
- WP-33.8 Full Flutter suite/build and Emulator validation recorded in `TEST_REPORT.md`. Isolated Runtime Fake now measures no-change at 100–10,000 (3 runs each: fixed 8 journal queries, 0 events, 0 SQLite row changes); it also covers one material create and cursor-safe failed hydration. Other event workloads and Emulator cost proxies remain open.
- WP-33.9 Migration/rollback plan, v26→v27 migration and 24-hour persistent reconciliation implemented. Backend deployment is complete; readiness for broad client release still depends on additional delta entity/pagination evidence and manual device checks.
- WP-33.10 removes full `wordBank`/`wordContexts` listing from ordinary delta catalog polls, hydrates journal events by document ID, and separates word-bank baseline/reconciliation scopes from catalog scopes. Debug-only count logs omit account and document identifiers. Details and limits: `WP-33.10.md`.
- Follow-up read-amplification fix: manual sync no longer forces a full word-bank list; catalog and word-bank baselines capture journal high-water before the snapshot so the next delta does not replay the entire history. A failed child hydration after a saved catalog snapshot backs off full reconciliation for one hour instead of retrying every 2–15 minute catalog poll. No device or billing verification has been run for this follow-up.

## WP-33.11–33.16 low-read follow-up (in progress)

### Phase 2 local implementation follow-up (2026-12-04)

- Snapshot and Progress Snapshot Rules now preserve Owner/assigned Reader isolation and server-write-only revisions; Sync V2 Rules allow only required Journal scopes, not internal receipts. Emulator rules verify cross-account denial and client write denial.
- The previous progress 400 root cause is the deployed `FAILED_PRECONDITION: Publish the material first.` precondition. It is removed locally; Emulator confirms a progress checkpoint can precede Catalog publication without creating a material.
- `account-snapshot-backfill.cjs` and `tool/backfill_account_snapshot.cjs` build current catalog metadata plus sparse progress and atomically publish both with Sync State. Re-runs preserve cursor high-water and do not write source collections. The tool refuses execution without explicit write-pause/projector-drained confirmation and refuses catalog documents beyond the 700 KiB safety line.
- The one-time real-account metadata inventory yielded a provisional serializer estimate of Catalog Snapshot **456,009 bytes** and Progress Snapshot **8,818 bytes**; source path-to-parent mapping has not been rechecked by production Backfill. No audio, SRT, or Learning bodies were fetched. Storage is deferred based on this estimate because one Firestore document permits atomic Snapshot/Journal/State updates. Backfill stops above 700 KiB; a Storage/shard fallback is still open.
- WP-33.17 Runtime changes: `ProgressSyncPolicy` centralizes 15-second local saves, 120-second foreground progress-only sync and seek debounce. Pause/material switch/completion/lifecycle request priority flush; rapid seeks debounce and merge. Repeated identical position/state skips SQLite/outbox writes. Only never-attempted same-stream Outbox work is coalesced; retryable/in-flight opId and payload hash stay stable, and a server receipt rebases subsequent unsent same-stream work. Preview still suspends formal progress. Debug `ELP_SYNC_PROGRESS` records local/remote checkpoints, coalescing, commits, pulls and conflicts.
- Latest Emulator evidence: `npm run test:firebase` **35 Node + 5 Flutter tests passed**; `flutter analyze --no-pub` **0 issues**; focused progress/runtime **33 passed**, progress/bootstrap/delta **37 passed**. These are local/demo Emulator results only.
- macOS smoke: `flutter run --no-pub -d macos` with the demo Emulator endpoint **built and launched**; stopped without signing in. No iPhone app installation or production Snapshot/Delta run was performed.
- Production Rules/Indexes/Functions remain unchanged in this follow-up. Real-account Backfill, projector enablement, production Snapshot GET verification, iPhone/macOS rebuilt-client acceptance, full test suite and final commit remain outstanding. Do not enable the default-off projector parameters before pausing writers and draining source triggers.

## WP-33.17 final local validation (2026-12-04)

- Focused progress, Runtime and player scheduler suite: **37 passed**. Includes fake-clock 120-second scheduling/priority bypass, 30 periodic windows in one simulated hour, no-change local sequence/outbox stability, unattempted coalescing, preservation of retried operation payload/hash, and Preview suspension.
- `npm run test:firebase`: **passed** on the demo Auth/Firestore/Storage/Functions Emulators. The new callable scenario accepts progress while the Material document is absent and proves an identical second checkpoint leaves canonical revision and Firestore update time unchanged.
- `flutter analyze --no-pub`: **0 issues**. `dart format --output=none --set-exit-if-changed .`: **396 files, 0 changed**. `node --check` and `git diff --check`: passed.
- macOS Debug App built and launched against `demo-english-learning-player` Emulator. It was not signed in; this is a launch smoke, not a user-account sync session.
- No production Firebase data/Functions were changed and no iPhone installation or cross-device production acceptance was run.

- Raw iPhone runs `222bad0d` and `cfed1c24` are recorded in `WP-33.11.md`; 282 progress requests are confirmed missing-document 404s, and the later automatic run entered delta. The original `other_sync_error` cause is not recoverable from that log. Request-level IDs/category classification and safe expected-404 accounting were added; a new device log is still required.
- WP-33.12 adds schema validator, size formula benchmark and source-file-name v28 migration. WP-33.14 now injects Snapshot/Sync State transports and SQLite importer into the production Flutter Runtime; initial_full takes one Catalog Snapshot GET and atomically applies metadata/high-water. Not-Ready exits with backoff and no legacy fallback.
- WP-33.13 Catalog Projector/V2 journal and WP-33.15 sparse progress projector remain behind server flags defaulting `false`. Safe account backfill/source boundary, out-of-order source fencing, >700 KiB Storage pointer, and projector-ready Emulator acceptance are not done; keep both flags off.
- WP-33.15 Runtime now gates initialized catalog polling on one Sync State GET, applies V2 payloads directly with cursor transactions, imports sparse progress, and does not hydrate bodies in the V2 background path. Runtime fake tests cover 10 idle rounds; a single actual Firebase Emulator ready bootstrap/delta path remains untested.
- WP-33.16 local Flutter suite, Functions/Rules plus 5 Flutter Emulator tests, and Android/iOS (unsigned)/macOS/Web builds completed; see [TEST_REPORT.md](TEST_REPORT.md). Open gates: Ready snapshot/delta Emulator scenarios at 291/1,000/5,000, large-snapshot strategy, complete playback/lazy Storage trace, and new iPhone before/after logs. No commit or production deployment was made for this follow-up.

## Current validation and limitations

### WP-33.17 Hardening in progress (2026-12-05)

- Work started from `main` at `62b0248d8520df3a41b080ec43290cc6711e7764`, with a clean working tree. No prior user changes were overwritten.
- Outbox now has a persisted dispatch fence and schema v30 migration. Existing progress operations are conservatively treated as possibly sent. Queue order blocks same-stream successors while an earlier sent/unknown operation remains unresolved. Canonical-equal backward seeks delete only unsent stale work; sent payloads remain immutable.
- Accepted same-stream commits alone rebase unsent successors and emit a Debug-only `progress_rebase` diagnostic. Progress Snapshot projection reads current source state inside its Firestore transaction, which makes duplicate/delayed/delete/re-create trigger handling converge and avoids high-water/journal writes for unchanged data.
- Catalog and Sparse Progress initialization/retry are separated in Runtime; cached audio also refreshes Progress, but the player no longer waits on that network read. Ordinary local-checkpoint pulses are non-forced; Runtime owns the 120-second interval. Automatic Catalog polling skips Progress, while startup/resume and network recovery wake its independent queue.
- Focused checks report 0 analyzer issues, 50 Dart tests passing, 6 Progress Snapshot Node tests passing, and `git diff --check` clean. `npm run test:firebase` passed: 39 Node tests plus 5 Flutter Emulator tests. macOS Debug build passed; runner attached, but the host could not foreground the UI. Full suite, iPhone, and cross-device behavior are unverified.
- SQLite regression observed 2 active Outbox rows after 20 local updates behind one unknown sent operation; the newer unsent state coalesced into one successor. Runtime Fake observed 1 Sync State GET per each of 10 unchanged polls. Neither is a production billing measurement.
- Do not deploy production Functions or modify production Firebase data as part of this hardening. User explicitly requested a reviewable working diff without commit/push.

- Latest final checks: `flutter test --no-pub --reporter json`: **755 passed, 6 skipped, 0 failed**; focused log/bootstrap/delta suite **20 passed**; `flutter analyze --no-pub`: **0 issues**; formatter **394 files, 0 changed**; `git diff --check`: passed.
- `flutter build web --release --no-pub`, `flutter build apk --debug --no-pub`, `flutter build macos --debug --no-pub`, and `flutter build ios --no-codesign --no-pub` all succeeded. Web Wasm dry run reported existing `flutter_tts` JS interop lint; Android/Apple builds emitted plugin migration warnings. No devices were exercised.
- Final `npm run test:firebase` passed 25 Node Rules/Functions/Storage tests and 5 Flutter Emulator transport tests. Emulator used the demo project; no production data writes occurred.
- Production verification: 11 Functions are ACTIVE (8 WP-33 journal triggers plus 3 pre-existing functions); Firestore index definitions are empty. Firestore Rules and only the 8 new journal Functions were deployed. Deployment restored the managed Cloud Functions service-agent role required by Eventarc. No materials were backfilled or changed.
- Device tests, browser acceptance, audio continuity under sync, 100–10k Emulator benchmark and actual billable reads are not yet verified.
- CodePilot Gateway was reachable but the ELP checkout was not registered/approved in its project registry. Docker-based runner was unavailable because its daemon was not running. Local tools were used for code/tests.
- Debug diagnostics are local only; installed client versions and actual production reads by device/collection remain unknown without a new App release and Cloud Monitoring/manual device checks. A macOS debug trace shows Catalog Snapshot GET 403 and progress callable POST 400s; see WP-33.11 and TEST_REPORT.

## Next actions

1. Expand Runtime delta coverage to wordBank/context updates/deletes, >100 event pagination, trigger delay, process restart and account switch; no-change benchmark and one targeted wordBank event are covered.
2. Add failure injection for process crash/replay, playback contention and cache/hash mismatch; measure Emulator usage separately.
3. Measure production Cloud Monitoring after App rollout; distinguish active client versions only with an approved version-reporting mechanism. Current Debug logs are not uploaded.
4. User will manually validate device behavior after building/installing a client from the updated source. To build with legacy full sync, set `--dart-define=ELP_SYNC_DELTA_ENABLED=false`.
5. Backend production deploy is complete; no material backfill, real account content write, or App release was performed.

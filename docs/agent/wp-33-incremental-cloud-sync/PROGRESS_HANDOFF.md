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

## Current validation and limitations

- `flutter test --no-pub --reporter expanded`: 636 passed, 5 skipped, 0 failed. `flutter analyze --no-pub`: 0 issues. `dart format --output=none --set-exit-if-changed .`: 378 files, 0 changed.
- `flutter build web --no-pub`, `flutter build apk --debug --no-pub`, `flutter build macos --debug --no-pub`, and `flutter build ios --no-codesign --no-pub` all succeeded. Web Wasm dry run reported existing `flutter_tts` JS interop lint; Android/Apple builds emitted plugin migration warnings. No devices were exercised.
- Final `npm run test:firebase` passed 25 Node Rules/Functions/Storage tests and 5 Flutter Emulator transport tests. Emulator used the demo project; no production data writes occurred.
- Production verification: 11 Functions are ACTIVE (8 WP-33 journal triggers plus 3 pre-existing functions); Firestore index definitions are empty. Firestore Rules and only the 8 new journal Functions were deployed. Deployment restored the managed Cloud Functions service-agent role required by Eventarc. No materials were backfilled or changed.
- Device tests, browser acceptance, audio continuity under sync, 100–10k Emulator benchmark and actual billable reads are not yet verified.
- CodePilot Gateway was reachable but the ELP checkout was not registered/approved in its project registry. Docker-based runner was unavailable because its daemon was not running. Local tools were used for code/tests.
- Debug diagnostics are local only; installed client versions and actual production reads by device/collection remain unknown without a new App release and Cloud Monitoring/manual device checks.

## Next actions

1. Expand Runtime delta coverage to wordBank/context updates/deletes, >100 event pagination, trigger delay, process restart and account switch; no-change benchmark and one targeted wordBank event are covered.
2. Add failure injection for process crash/replay, playback contention and cache/hash mismatch; measure Emulator usage separately.
3. Measure production Cloud Monitoring after App rollout; distinguish active client versions only with an approved version-reporting mechanism. Current Debug logs are not uploaded.
4. User will manually validate device behavior after building/installing a client from the updated source. To build with legacy full sync, set `--dart-define=ELP_SYNC_DELTA_ENABLED=false`.
5. Backend production deploy is complete; no material backfill, real account content write, or App release was performed.

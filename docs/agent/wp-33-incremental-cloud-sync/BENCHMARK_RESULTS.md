# WP-33.8 — Benchmark Results

日期：2026-12-04。本節以 baseline Fake REST / SQLite runs 對照一個新的實際 `FirebaseSyncRuntime.refresh()` Fake benchmark。兩邊都沒有連正式 Firebase；delta 網路回覆由 in-process HTTP Fake 提供。

## No-change catalog: Full Fake vs Delta Fake Runtime

Delta harness：`flutter test --no-pub test/features/sync/firebase_sync_delta_runtime_test.dart --reporter expanded`。先在真實 Drift `NativeDatabase.memory()` 建立 100–10,000 筆合成 cloud catalog，再讓所有 8 個 delta scope 回空頁；每一規模執行 3 次完整 Runtime refresh。Fake 精確攔截 FirebaseHttp request count/body bytes/response bytes；SQLite 以 `total_changes()` 比對每輪資料列異動數。p95 為 nearest-rank；n=3 即最大樣本。

| 教材數 | Full Fake requests | Delta Fake queries | Request 減少 | Full Fake response bytes | Delta request / response bytes | SQLite full 可見 writes / delta changed rows | Full refresh ms¹ / Delta median / p95 |
|---:|---:|---:|---:|---:|---:|---:|---:|
| 100 | 303 | 8 | 97.36% | 80,885 | 1,592 / 16 | 402 / 0 | 360.541 / 3 / 6 |
| 500 | 1,507 | 8 | 99.47% | 407,433 | 1,592 / 16 | 2,002 / 0 | 964.174 / 2 / 2 |
| 1,000 | 3,012 | 8 | 99.73% | 815,622 | 1,592 / 16 | 4,002 / 0 | 1,329.148 / 2 / 2 |
| 5,000 | 15,052 | 8 | 99.95% | 4,109,142 | 1,592 / 16 | 20,002 / 0 | 5,701.702 / 2 / 2 |
| 10,000 | 30,102 | 8 | 99.97% | 8,226,046 | 1,592 / 16 | 40,002 / 0 | 11,123.709 / 1 / 1 |

¹ Full refresh column is the single-run baseline measurement recorded in `BENCHMARK_BASELINE.md`; delta is the median of three new runs. This is descriptive, not a controlled latency comparison. The delta test uses 8 `runQuery` POSTs, each returning an empty `[]` (2 bytes); it issues no material document read, Storage request, or catalog write. The test executes the actual Runtime branch with an initialized v26 store and actual SQLite material catalog rows. Request reduction compares HTTP call counts only; body bytes are kept directionally separate because full path is GET response payload while delta sends query JSON.

## Interpretation and limits

- No-change per-material metadata reads fell from one per material in the measured full Fake path to **zero** in the measured delta Fake path (100% reduction for that specific document check). The 95% target for no-change per-material metadata checks is met in this Fake scenario.
- The delta Runtime benchmark verifies 8 HTTP calls, 0 event docs, 0 material reads, 0 Storage calls and 0 SQLite changed rows at all five local catalog sizes. It does **not** establish billable Firestore reads: empty query billing, indexes and Emulator usage metrics were not measured.
- After correcting the REST `runQuery` resource path, no-change JSON request body upload is 1,592 bytes and response is 16 bytes per refresh in this Fake endpoint setup. TLS, headers, auth tokens, compression and real network behavior are excluded. Firestore's REST contract puts the parent in the URL and the structured query in the body; the Emulator exposed the prior duplicate-parent request.
- Runtime event tests additionally prove one material create hydrates the authoritative Firestore document, applies the catalog row, and then persists its cursor; an invalid authoritative document leaves the staged event pending with cursor unchanged. Independent subtitle/Learning/progress/library/wordBank hydration, delete/update bursts, >100 pagination, trigger delay and Runtime Emulator end-to-end remain untested.
- Baseline SQL writes are visible writes from the full catalog replace path; delta `total_changes()` is the actual per-run SQLite row-change counter (0 for an empty feed). It does not count SQL reads/statements; those remain uninstrumented.
- First delta initialization still runs the full refresh, so these values apply only after the scopes are initialized and feature flag is enabled. The source flag now defaults on; production Rules and triggers are deployed, but an App release and production runtime measurements have not been performed.
- Emulator scale/cost benchmark, actual Firestore reads/writes, Storage transfer bytes, first playback, peak RSS, audio continuity and physical device/browser measurements remain outstanding.

## Related validation

- `flutter test --no-pub test/features/sync/firebase_sync_delta_runtime_test.dart --reporter expanded`: **4 passed**, including 100–10,000 no-change runtime benchmark, material create/cursor persistence and failed-hydration replay behavior.
- Full Flutter regression and platform builds: see [TEST_REPORT.md](TEST_REPORT.md).

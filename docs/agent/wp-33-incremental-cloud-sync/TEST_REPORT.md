# WP-33 — Test Report

日期：2026-12-04（Asia/Taipei）

## Baseline

- `flutter test --no-pub --reporter expanded`: 612 passed、5 skipped、0 failed；已在 WP-33 harness 加入後重跑完成。
- `flutter test --no-pub --reporter expanded tool/wp33_catalog_baseline_benchmark_test.dart`: PASS；3×每一規模的獨立 SQLite NativeDatabase integration。數值在 [BENCHMARK_BASELINE.md](BENCHMARK_BASELINE.md)。
- `flutter test --no-pub --reporter expanded tool/wp33_sync_baseline_benchmark_test.dart`: PASS；production Runtime/REST path 由 in-process Fake responses 驅動，計數和範圍限制見 [BENCHMARK_BASELINE.md](BENCHMARK_BASELINE.md)。
- `npm run test:firebase`: PASS；19 Node Rules/Functions/Storage tests 與 5 Flutter Emulator transport tests通過。Emulator only，未接正式 Firebase；執行時有 Drift 多 database warning（既有測試 harness）及 Firebase Emulator rules-engine Java deprecated Unsafe warning，均非失敗。
- 首次 benchmark compile 因測試缺少 Drift `Variable` import 失敗，修正後重跑通過；這不是產品回歸。
- `dart format --output=none --set-exit-if-changed .`: PASS，369 files、0 changed。
- `flutter analyze --no-pub`: PASS，0 issues。
- Web JS build、原生 build/device 未於本次 baseline 執行。

## 最終驗收

待最佳化實作後補入 Dart format、Flutter analyze、unit/widget/integration、Firebase Auth/Firestore/Storage Emulator、Rules、migration 及四平台相容性證據。未實測的平台不宣稱 PASS。
# WP-33.2 targeted verification

- `flutter test --no-pub --reporter expanded test/features/sync/sqlite_sync_delta_store_test.dart`: **8 passed** after v26 bootstrap state addition.
- `flutter test --no-pub --reporter expanded test/features/learning_content/learning_repository_test.dart test/features/learning_content/learning_sync_test.dart test/features/learning_content/personal_learning_test.dart`: after updating existing schema-version assertions to 26, **36 passed**.
- `flutter analyze --no-pub`: **0 issues** after cursor/migration implementation.
- Full suite will be repeated under WP-33.8 after protocol implementation.

# WP-33.3 targeted verification

- `node --test test/firebase/sync_delta_writer.test.cjs`: **4 passed** (operation mapping, retry dedupe, deletion, identity validation).
- `flutter test --no-pub --reporter expanded test/features/sync/sqlite_sync_delta_store_test.dart test/features/sync/firebase_sync_delta_transport_test.dart test/features/library/cloud_catalog_delta_test.dart`: **13 passed** (scope/bootstrap/replay/rollback/order/migration; REST query shape and event validation; catalog upsert/delete/no-op).
- `npm run test:firebase`: **25 Node Emulator tests + 5 Flutter Firestore Emulator tests passed**, including Admin direct Firestore write → Functions journal creation and Owner/Reader journal Rules.
- `flutter analyze --no-pub`: **0 issues**; scoped `dart format --set-exit-if-changed`: passed.
- A runtime-delta assertion was temporarily added to the existing long sync Emulator test; it exceeded that test's 30-second timeout while replaying multiple entity feeds. The assertion was removed from that test. Runtime delta end-to-end pagination/hydration remains unverified and is retained as a WP-33.8 gap; the default-off feature flag prevents changing current production behavior.

# WP-33.4 hydration coalescing

- Runtime delta event order prioritizes material metadata, paired subtitle, Learning, then progress before library/standalone and word bank feeds. Playback start retains its existing immediate subtitle/Learning/progress hydration path.
- Repeated events with the same entity hydration key share one Future per refresh pass; repeated material results are reported once. This reduces duplicate reads when journal events fan out for one material. No P0/P1/P2 queue or active-playback scheduler was added; current event feed order is a coarse priority only.
- `flutter test --no-pub test/features/sync/sqlite_sync_delta_store_test.dart test/features/sync/firebase_sync_delta_transport_test.dart`: **11 passed**.
- `flutter analyze --no-pub`: **0 issues**. Targeted suite does not instantiate FirebaseSyncRuntime, so direct assertion of hydration coalescing and impact on playback remain unverified.

# WP-33.5 adaptive scheduling

- `SyncLanding` now uses one-shot adaptive polling: due local work remains at 5 seconds; idle local queue checks back off from 15 seconds to 5 minutes. Catalog reconciliation backs off from 2 to 15 minutes after repeated idle checks. App resume, sync opt-in and non-offline connectivity changes request an immediate pass; connectivity recovery clears transient view-model retry delay.
- Unexpected thrown failures use a 5-second exponential base, capped at 5 minutes, with 0.75–1.25 jitter. Existing persistent outbox retry/lease remains authoritative for individual operations.
- `flutter test --no-pub test/features/sync/adaptive_sync_schedule_test.dart test/features/sync/sync_landing_test.dart`: **3 passed**. Policy duration/caps and opt-in launch covered; real network transitions, retry timing, playback contention and timer behavior under OS background throttling are unverified.
- `flutter analyze --no-pub`: **0 issues**. This remains polling-based; local outbox mutation does not wake the scheduler immediately. Remote reconciliation is bounded at 15 minutes while idle.

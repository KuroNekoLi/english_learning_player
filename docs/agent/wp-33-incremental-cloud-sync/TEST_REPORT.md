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
- At WP-33.3, a runtime-delta assertion in the existing long Emulator test exceeded its 30-second timeout while replaying multiple entity feeds, so it was removed. WP-33.8 later added an isolated Fake Runtime test; Runtime Emulator behavior and multi-entity hydration remain open.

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

# WP-33.7 debug diagnostics

- Delta/full catalog runs now emit a Debug-only `ELP_SYNC` aggregate trace with random run ID, trigger source, mode, first cursor timestamp before/after, delta query page count, journal event count, material document read count, unique hydration count/duration, cursor ACK count, total duration and sanitized failure code.
- WP-33.7 transport tracing now emits Debug-only `ELP_SYNC_RUN` lifecycle, `ELP_SYNC_HTTP` request/response status and transfer direction/category/bytes, `ELP_SYNC_HTTP_BODY` received-byte completion, and `ELP_SYNC_EVENT` background audio download/cache events. Run IDs join Firestore/Storage calls with incremental catalog summaries. Logs exclude raw account/entity IDs, paths, URLs, request/response bodies, subtitle text and credentials. Manual iPhone validation has not yet been run on this source revision.
- Trace deliberately omits account UID, entity/document IDs, payload text and signed URLs. It is not part of the Release UI and is disabled outside `kDebugMode`.
- New per-run totals group HTTP requests, Firestore documents decoded, request/response bytes and failures by normalized category; individual events retain method/status/duration. These are client-observed operations, not billable-read counts. Cache hit/miss, SQLite transaction count, separate catalog update time and playback impact remain uninstrumented. No Emulator billing or device verification has been run for this follow-up.
- `flutter test --no-pub test/core/firebase/firebase_sync_log_test.dart`: **5 passed** for nested Firestore collection labels, request-scoped expected 404 accounting, journal `POST runQuery` pull/read direction and counts, Storage object categories, run/request correlation, and identifier/path omission. Native and browser Firebase HTTP adapters are instrumented; device/browser runtime validation remains outstanding.
- `flutter analyze --no-pub`: **0 issues**. A focused test of delta runtime logging is deferred to WP-33.8 because no compact Runtime test harness exists yet.

# WP-33.8 regression run

- `flutter test --no-pub --reporter expanded`: **631 passed, 5 skipped, 0 failed** after all WP-33.2–33.8 code changes. This covers the full current unit/widget suite including the four new delta Runtime benchmark/hydration/replay tests; the five skips remain explicit and are not treated as passes.
- After the Emulator exposed a malformed Firestore REST `runQuery` route (the parent was duplicated between URL and body), the transport now places the scoped parent in the URL and only `structuredQuery` in the body. The focused transport/runtime tests, full Flutter suite, analyzer and formatter were rerun successfully. The corrected REST query shape is covered by transport unit tests; a direct authenticated REST `runQuery` against Emulator and full Runtime→trigger→hydrate Emulator test remain open.
- `flutter analyze --no-pub`: **0 issues** after runtime diagnostics and adaptive scheduling changes.
- A new isolated Fake `FirebaseSyncRuntime` suite verifies empty feeds, one material create plus authoritative hydration/cursor persistence, and failed hydration retaining the staged event with cursor unchanged. It runs a three-sample no-change comparison at 100, 500, 1,000, 5,000 and 10,000 local synthetic catalog rows; measured values and limits are in `BENCHMARK_RESULTS.md`.
- `flutter build web --no-pub`: **succeeded** (`build/web`). Flutter's Wasm dry-run emitted three existing `flutter_tts 4.2.5` `invalid_runtime_check_with_js_interop_types` findings; they did not block the standard Web build. No app source issue was reported by that dry run.
- Platform builds: `flutter build apk --debug --no-pub` **succeeded**; `flutter build macos --debug --no-pub` **succeeded**; `flutter build ios --no-codesign --no-pub` **succeeded** (release configuration, unsigned); Web succeeded as above. Existing plugin warnings: Android KGP migration (flutter_tts/shared_preferences_android); Apple builds note flutter_tts does not yet support Swift Package Manager. These are build warnings, not device acceptance.
- `npm run test:firebase`: **25 Node Rules/Functions/Storage tests + 5 Flutter Emulator transport tests passed**. Emulator launched as `demo-english-learning-player`; no production Firebase data was used. Output includes the existing Drift multiple-database debug warning, Firebase rules-engine Java `Unsafe` deprecation warning, and ADC presence warning (non-emulated service attempts are blocked for demo project).
- Device playback, Web browser UX, multi-entity/pagination delta behavior and cross-platform client-to-client delta E2E remain unverified; build success does not cover those behaviors.

# WP-33.9 periodic reconciliation and authenticated REST query

- SQLite schema upgraded from v26 to v27 with nullable `last_reconciled_at_ms`; migration preserves initialized scope data. v24→v27 and v26→v27 migration tests pass.
- Delta Runtime stores a 24-hour reconciliation deadline per scope. An expired deadline runs a complete catalog/hydration pass; only a successful pass records the new timestamp. The next refresh resumes eight scoped journal queries. Store tests cover due/not-due boundaries and transactional timestamp updates.
- `npm run test:firebase`: **25 Node Emulator tests + 5 Flutter Emulator tests passed**, including Auth Emulator owner creation → Functions journal trigger → authenticated scoped Firestore REST `runQuery` reading the emitted event.
- `flutter test --no-pub --reporter expanded`: **636 passed, 5 skipped, 0 failed**. This updates prior schema-version assertions and covers periodic reconciliation, v27 migration and existing regressions.
- `flutter analyze --no-pub`: **0 issues**. `dart format --output=none --set-exit-if-changed .`: **378 files, 0 changed** after formatting the modified sources.
- Device/manual acceptance remains with the user. `ELP_SYNC_DELTA_ENABLED` now defaults on in source and can be disabled using `--dart-define=ELP_SYNC_DELTA_ENABLED=false`.

# WP-33 production backend deployment (2026-12-04)

- Target: Firebase project `english-learning-player-auth` (project number `577523898008`).
- Firestore Rules deployed and released. The journal path grants scoped Owner/Reader reads and denies client writes. Firestore index definitions are empty (`indexes: []`, `fieldOverrides: []`); no composite indexes were added.
- Deployed eight Functions: `journalMaterialChange`, `journalProgressChange`, `journalSubtitleChange`, `journalWordBankChange`, `journalLibraryChange`, `journalLearningChange`, `journalWordContextChange`, and `journalStandaloneSubtitleChange` (all `us-central1`). Production listing verified all eight ACTIVE. Three pre-existing Functions (`openMaterialPlayback`, `provisionReadOnlyLogin`, `syncProgress`) remain ACTIVE and were not redeployed.
- Deployment required restoring the managed Cloud Functions service-agent role on `service-577523898008@gcf-admin-robot.iam.gserviceaccount.com` for Eventarc provisioning. The Firebase deployment then completed successfully.
- Source defaults `ELP_SYNC_DELTA_ENABLED` to true; explicit `--dart-define=ELP_SYNC_DELTA_ENABLED=false` keeps a build-time rollback path. No Flutter App release was performed, so installed clients retain their current behavior until updated.
- No production material backfill, content write/delete, or account data modification was performed. This is backend deployment evidence; manual device, cross-client and production runtime acceptance remain open.
- Validation in this turn: Flutter suite **636 passed, 5 skipped, 0 failed**; Flutter analyzer **0 issues**; Firebase Emulator suite **25 Node + 5 Flutter tests passed**. The full formatter check reported **378 files, 0 changed** before this turn's documentation-only edits; the two flag-modified Dart files were formatted and unchanged by `dart format`.

# WP-33.10 Firestore cost optimization

- `flutter test --no-pub test/features/sync/firebase_sync_delta_runtime_test.dart --reporter expanded`: passed, including the new check that uninitialized word bank scopes do not cause a catalog baseline retry and are omitted from the delta feed until their own baseline succeeds.
- Added an Emulator assertion to the word bank convergence flow: one `wordBank` journal event hydrates the named document using the targeted path; diagnostics report one targeted read.
- `flutter analyze --no-pub`: **0 issues** after the WP-33.10 source changes.
- `flutter test --no-pub --reporter expanded`: **645 passed, 5 skipped, 0 failed** across the working tree.
- `npm run test:firebase`: **25 Node tests + 4 Flutter Emulator transport tests passed**. The Emulator used `demo-english-learning-player`; it did not access production data.
- `flutter analyze --no-pub`: **0 issues**; `dart format --output=none --set-exit-if-changed .`: **380 files, 0 changed**.
- These local/Fake/Emulator results do not measure production billable reads. No App release or production Cloud Monitoring comparison was performed.

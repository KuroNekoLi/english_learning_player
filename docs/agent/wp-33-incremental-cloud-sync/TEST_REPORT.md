# WP-33 — Test Report

日期：2026-12-04（Asia/Taipei）

## Production recovery update — 2026-12-05

- Firestore Rules were deployed to `english-learning-player-auth`; Owner/assigned Reader boundaries and server-write-only snapshot/journal fields were retained. The earlier iPhone Snapshot GET 403 is addressed by this Rules release; post-release device confirmation is still pending.
- Backfill required single-field `ownerId` Collection Group indexes for `subtitleTracks` and `learningDocuments`. They were deployed through `fieldOverrides`; both reached `READY` before the Backfill was retried.
- Production Backfill completed after the user confirmed all account writers were paused. Read-back confirmed `catalogReady=true`, `progressReady=true`, epoch `1`, Catalog/Progress revision and high-water `0`, with matching Sync State epoch/revisions.
- Backfill result: 402 materials, 77 folders, 797 subtitle manifests, 378 Learning manifests, 317 standalone subtitle manifests, 27 sparse progress entries. Estimated Catalog document size 536,102 bytes; Progress 9,152 bytes. Read-back found no duplicate material IDs or missing folder references. No audio or content bodies were downloaded; source collections were not modified.
- The production indexes and Backfill were successful, but Catalog and Progress Snapshot projector Functions are still not deployed/enabled. Catalog event ordering has not passed the required source-order acceptance, so projectors were deliberately left off. iPhone Snapshot GET success and ongoing production delta behavior remain unverified.
- New iPhone run `e2066d33`: Account Snapshot GET returned HTTP 200 and one Firestore document (2,437,477 response bytes); the client then failed with `other_sync_error` before cursor advance or Progress Snapshot fetch. A local probe against the actual Backfilled Snapshot reproduced `invalid_account_snapshot`: Flutter rejected `cueProjection: bilingual`, although subtitle sync already accepts both `original` and `bilingual`.
- Fixed the Snapshot validator to accept both manifest projection values and updated the schema contract. The actual production Snapshot then decoded and applied successfully in a disposable in-memory SQLite database. `flutter test --no-pub test/features/sync/account_snapshot_bootstrap_test.dart`: **5 passed**; `flutter analyze --no-pub`: **0 issues**; formatter and `git diff --check`: passed. The test fixture now includes `bilingual` to prevent regression.
- A rebuilt iPhone run is still required to verify the fix on device; the 2.44 MB figure is the REST JSON response body for one Firestore document, not an audio/SRT/Learning body download and not a billable-read count.
- `flutter build ios --no-codesign --no-pub`: **PASS**, produced `build/ios/iphoneos/Runner.app` (42.0 MB). Unsigned; it was not installed on the iPhone.
- Latest user-provided successful iPhone runs: manual `6c51b5e7` completed `sync_state_idle`, cursor `1:0 → 1:0`, one Sync State GET (one document), no Snapshot/Journal/Material hydration/Progress Snapshot; network-restored `a0cf2747` also completed idle with one Sync State GET and no content requests. The manual run additionally made one `firestore_materials` list preflight GET (responseBytes 1,861, document count unknown in that client log).
- Traced the extra manual GET to `_syncMedia()` doing `checkCollectionAccess(pageSize=1)` before checking local Outbox due work. The access check is now gated on due upload work (after manual permission-retry requeue); no-due media passes skip it, while due uploads still check Firestore before Storage. The access check now parses the list envelope so the diagnostic can report returned-document count.
- `test/features/sync/firebase_sync_delta_runtime_test.dart`: **11 passed**, including no-due skip and due-work preflight cases. These test results are local fake transport evidence; a new iPhone run is still needed to verify the query reduction.
- After the idle media preflight change, `flutter build ios --no-codesign --no-pub` was rerun successfully; the generated iOS app remains unsigned and was not installed.

## WP-33.17 — Playback Progress Optimization

- Focused `progress_sync_test.dart`, `firebase_sync_delta_runtime_test.dart`, and `player_progress_scheduler_test.dart`: **37 passed**.
- `npm run test:firebase`: **passed** using demo Auth/Firestore/Storage/Functions Emulators. New callable test accepts progress before Material publication without creating a Material; repeating the same position/state keeps canonical revision and Firestore update time unchanged.
- `flutter analyze --no-pub`: **0 issues**. `dart format --output=none --set-exit-if-changed .`: **396 files, 0 changed**. `node --check firebase-functions/index.cjs`, `node --check test/firebase/progress_sync_emulator.test.cjs`, and `git diff --check`: passed.
- Fake-clock policy check allowed **30** 120-second periodic windows across one simulated hour. Runtime tests verify the 120-second boundary and forced bypass; this measures client policy, not billed Firestore reads.
- macOS Debug App built and launched against the demo Emulator; no sign-in or progress sync was performed on that running App.
- Production deployment/data writes, iPhone installation, two-device resume, OS-suspended delivery and production read-cost measurement remain unverified.

## WP-33.17 Hardening — 2026-12-05

- Added regressions for a backward seek to the existing Canonical position clearing a newer unsent checkpoint, and for a possibly dispatched operation retaining its original payload/hash while a later state queues behind it. The queue now prevents a later same-stream operation from overtaking an unresolved dispatched operation. Successful same-stream Rebase emits a Debug-only `progress_rebase` event.
- SQLite schema v30 adds `sync_outbox.first_dispatched_at_ms`. Migration marks all historical progress Outbox rows as possibly dispatched because previous dispatch cannot be inferred safely. New operations stay mergeable until claimed; claim persists the fence before transport can be called.
- Added Progress Snapshot projector coverage for lower-revision pure reducer input and delayed old trigger events. Projector transactions read current source state, including absent/re-created documents, and leave Snapshot/Sync State/Journal high-water unchanged when the projection already matches.
- Runtime bootstrap now attempts Sparse Progress initialization after Catalog Snapshot; subsequent Progress failures are separately logged/deferred so Catalog can proceed. Cached-material playback starts a remote Progress refresh without waiting for it. Ordinary local-checkpoint pulses are non-forced and the Runtime alone enforces 120 seconds; automatic Catalog polling skips Progress, while startup/resume and network recovery can wake its independent queue.
- Focused `flutter analyze --no-pub`: **0 issues**. Focused progress, player scheduler, V2 Runtime, and schema migration tests: **50 passed**. `node --test test/firebase/progress_snapshot.test.cjs`: **6 passed**, including delayed delete after re-create. `git diff --check`: passed.
- Request/Outbox observations from those tests: after 20 successive local checkpoints behind one unresolved dispatched operation, active progress Outbox rows remained **2** (one immutable sent/unknown operation plus one coalesced latest successor); seeking back to Canonical with no sent operation left **0** pending rows. Initial Runtime bootstrap recorded **1 Account Snapshot fetch, 1 Sync State GET, and 1 Sparse Progress Snapshot fetch** via test transports; each of the next 10 idle polls recorded **1 Sync State GET** and no other scope fetch. These are test-harness counts, not live Firebase billing data. No production before/after request measurement was made.
- `npm run test:firebase`: **39 Node tests + 5 Flutter Emulator tests passed** on the demo Auth/Firestore/Storage/Functions Emulators after this hardening change. Standalone `node --test test/firebase/progress_snapshot.test.cjs`: **6 passed**. macOS Debug build **succeeded**; `flutter run` built and attached a VM service, but the host reported `Failed to foreground app; open returned 1`, so UI/manual playback acceptance was not completed.
- Not run for this hardening change: full Flutter suite, iPhone or two-device validation. No production Firebase writes, deployment, commit, or push were performed.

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

# WP-33.11–33.12 follow-up

- Full `flutter test --no-pub --reporter json`: **742 passed, 5 skipped, 0 failed** after source filename v28 migration and snapshot transport tests. Existing migration assertions were updated to expect current schema v28.
- `dart analyze`: **0 issues**. `dart format --output=none --set-exit-if-changed .`: **385 files, 0 changed**. `git diff --check`: passed.
- `flutter test --no-pub test/core/db/local_database_media_migration_test.dart test/features/library/audio_import_test.dart test/features/sync/firebase_sync_delta_runtime_test.dart`: **23 passed**. `flutter test --no-pub test/features/sync/firebase_account_snapshot_transport_test.dart`: **2 passed**.
- `node --test test/firebase/account_snapshot_size.test.cjs`: **1 passed**; five synthetic sizes recorded in [SNAPSHOT_SIZE_BENCHMARK.md](SNAPSHOT_SIZE_BENCHMARK.md). No production read/cost measurement is implied.
- `npm run test:firebase`: **passed** on the demo Auth/Firestore/Storage/Functions Emulators, including existing Rules/Functions tests and 5 Flutter Emulator transport tests. These tests do not yet exercise snapshot projector/backfill or Progress Snapshot behavior.
- No new iPhone device log, Firebase Emulator snapshot/projector run, cross-platform build, production deploy, or real-account backfill was performed for WP-33.11–33.12. Startup failure cause and before/after device comparison remain unverified.

# WP-33.13–33.16 implementation follow-up

## User-provided macOS Debug observation (2026-12-04)

- Source: `貼上的文字.txt` (202 lines; launch command explicitly uses `--device-id=macos`, so not iPhone). Parsed 31 sync runs and 32 HTTP requests: 1 Word Context GET 200, 3 Account Snapshot GET 403, and 28 Progress Function POST 400. These are HTTP observations, not billable Firestore reads.
- The first startup Runtime summary reports `initial_full_snapshot`, `snapshotFetches=1`, empty cursor before/after, and zero journal/material/hydration reads; Snapshot GET returned 403. Resume runs repeated one denied Snapshot GET. This confirms the new Runtime path and fail-closed behavior in this macOS build; successful bootstrap is blocked by authorization/readiness until the project Rules/claims are verified.
- Progress writes repeatedly return 400. The attached older log reports body length only, so the cause is unconfirmed. Runtime now extracts only an allowlisted Firebase error enum (never server message/payload) and reports `partial` when caught HTTP request failures occur; focused regression tests cover both. A rebuilt client is required to see those diagnostics. Request sizes vary, and no operation IDs are logged, so it is not proven to be one item retried.
- There is no new iPhone run in this attachment and no Firebase billing export/monitoring evidence.

## Final local validation after Runtime and log follow-up

- `dart format --output=none --set-exit-if-changed .`: **394 files, 0 changed**.
- `flutter analyze --no-pub`: **0 issues**.
- Focused `flutter test --no-pub test/core/firebase/firebase_sync_log_test.dart test/features/sync/account_snapshot_bootstrap_test.dart test/features/sync/firebase_sync_delta_runtime_test.dart --reporter expanded`: **20 passed**. Covers allowlisted service error extraction, the `partial` result label, and Library `materialDeleted` upsert removal while preserving local media.
- `flutter test --no-pub --reporter json`: **755 passed, 6 skipped, 0 failed**.
- `git diff --check`: passed.
- Android debug APK, macOS debug, and Web release builds succeeded earlier in this turn. The final HTTP diagnostic/result-label changes were revalidated by the full Flutter suite and analyzer, then `flutter build ios --no-codesign --no-pub` was rerun successfully (**Runner.app, 42.0 MB**). iOS remains unsigned and was not installed on a device; Android/macOS/Web were not rebuilt after the final HTTP logging-only changes.

- `flutter test --no-pub --reporter json`: **745 passed, 5 skipped, 0 failed** after adding Sync State transport tests. The new tests validate one-document GET decoding; they do not claim Runtime gate or SQLite bootstrap behavior.
- `dart analyze`: **0 issues**; `dart format --output=none --set-exit-if-changed .`: **388 files, 0 changed**; `git diff --check`: passed.
- `npm run test:firebase`: **34 Node tests + 4 Flutter Emulator transport tests passed**. New Catalog/Progress projector triggers loaded with default-off flags; the suite did not exercise a ready-backfill projection path.
- `node --test test/firebase/catalog_projector.test.cjs test/firebase/progress_snapshot.test.cjs`: **7 passed**. Account snapshot size test: **1 passed**.
- Safe backfill/source-order boundary, >700 KiB Storage pointer, SQLite snapshot import, Sync State Runtime gate, cross-platform builds and iPhone after-log comparison remain incomplete. WP-33.16 acceptance remains open.

# Phase 2 Runtime/Backfill follow-up — 2026-12-04

- Root cause confirmed in deployed Function source and observed response size: `syncProgress` rejected a checkpoint with `FAILED_PRECONDITION: Publish the material first.` before progress transaction work. The material existence read and rejection were removed. Emulator Runtime test now commits progress for a locally known, remotely unpublished material; no Catalog material is created.
- Firestore Rules were narrowed to owner/assigned-reader `get` for Snapshot/Sync State and reads of named Journal collections only. Snapshot, Progress Snapshot, Sync State and Journal writes are denied; internal receipts are not client-readable. Other account access remains denied.
- Added Admin SDK Snapshot Backfill tool with explicit maintenance-pause and projector-drained flags, collection-group metadata reads, existing cursor preservation, same-transaction catalog/progress/state publication, safe retry, and safe-size rejection above 700 KiB. The tool was exercised against Emulator only; it was not run against the user account.
- Account source inventory read earlier at one shared Firestore `readTime`: 361 Materials, 796 Library Changes, 315 standalone subtitle manifests, 643 subtitle-track source documents, 321 Learning current source documents, 26 sparse progress entries, 73 Word Bank rows, and 492 Word Context rows. A local metadata-only projection estimates Catalog Snapshot at about **456,009 bytes** and Progress Snapshot at about **8,818 bytes**. Source path-to-parent matching has not been rechecked by running the production Backfill, so treat these as provisional serializer estimates, not stored document sizes or billed-read counts. No content bodies were downloaded.
- `npm run test:firebase`: **35 Node Rules/Functions tests + 5 Flutter Emulator transport tests passed** on the demo project after fixing the manual retry path. No production Firebase write was made. Emulator output included its existing ADC warning; all target service requests used the demo Emulators.
- `flutter analyze --no-pub`: **0 issues**. Focused progress/runtime tests: **33 passed**; focused progress/bootstrap/delta tests: **37 passed**. Runtime test covers 120-second background throttle and immediate priority flush; progress test covers latest queued checkpoint coalescing. `node --check` passed for changed Functions and Backfill scripts.
- `flutter run --no-pub -d macos` against demo Auth/Firestore/Storage/Functions Emulator: **App built and launched**. It was stopped after the smoke check; no signed-in account or production endpoint was used. `dart format --output=none --set-exit-if-changed .`: **394 files, 0 changed**; `git diff --check`: passed.
- Remaining before production activation: deploy the tested Rules/Indexes/Functions; pause all account writers and prove projector queue drained; run the real-account Backfill and verify saved record counts/high-water; enable projector flags only after Ready; run a fresh macOS/iPhone build against deployed services. These steps were not claimed as passed here.

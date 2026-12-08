# WP-33 — Incremental Cloud Sync & Data Consistency

狀態：WP-33.11–33.16 的 snapshot bootstrap、Sync State gate、sparse progress 與 direct delta 已接入 Flutter Runtime；本機測試和四平台建置已完成，整體最終驗收仍未達成。Client `ELP_ACCOUNT_SNAPSHOT_SYNC_ENABLED` 預設開啟；server `ELP_ACCOUNT_SNAPSHOT_ENABLED` 與 `ELP_PROGRESS_SNAPSHOT_ENABLED` 預設關閉，且尚未安全 backfill/驗證 Ready projector。因此目前新 client 遇到未 Ready 的 Snapshot 會帶 backoff 等待，不會退回舊版昂貴 full sync。部署 readiness、Emulator 成功路徑、大型帳號和真機驗證仍是發布阻擋項。本文件集把已觀察證據、量測數據、決策及未驗證條件分開記錄。

## WP-33.17 Playback Progress Synchronization Optimization

- Progress cadence, Outbox coalescing, priority flush, sparse pull and progress diagnostics: see [WP-33.17](WP-33.17.md).
- Local 15-second persistence and foreground 120-second progress-only uploads are event-driven; OS suspension can delay only the cloud attempt, not local durability.
- Identical canonical position/state does not rewrite canonical Firestore progress, so it does not fan out a journal or snapshot projection event.
- Current validation and limitations are recorded in [TEST_REPORT.md](TEST_REPORT.md).

## Phase 2 Runtime/Backfill follow-up (2026-12-04)

- 本機 Rules 現在允許同帳號 Owner／指定 Reader 讀取 catalog/progress Snapshot、Sync State 與必要 Journal；Receipts 和其他帳號仍不可讀，Client 無法寫入後端投影或 revision。正式 Rules 尚未部署。
- 已確認先前 Progress callable 的 HTTP 400 對應 `FAILED_PRECONDITION: Publish the material first.`；該檢查會額外讀 Material 並阻擋孤立 Progress。已移除 Material 讀取/存在性限制；Firestore Emulator 上未發布教材 Progress 可成功提交，且不建立 Catalog Material。
- 增加可重跑 Backfill tool：集合群組讀取 subtitle/Learning current manifests，僅寫 Snapshot、Sparse Progress Snapshot、Sync State；high-water 沿用 Journal 游標，不生成沒有 Journal event 的合成序號。執行需明確確認寫入暫停與 projector queue 已排空。Emulator 測試覆蓋原子 Ready 發布及重跑。
- 根據一次性帳號 metadata 盤點所做的 Snapshot 離線序列化估算約 456 KB，低於 700 KiB 安全線；來源路徑對應仍需在正式 Backfill 執行時逐筆驗證。本階段保留 Firestore 單文件：它比 Storage 物件加 Firestore high-water 的雙發布流程簡單，且 Projector 可在同一 Firestore transaction 更新 Snapshot、Journal、Sync State。超過安全線時 Backfill 會停止；大型帳號 Storage fallback 尚未實作。
- WP-33.17 follow-up：播放進度改由 `ProgressSyncPolicy` 管理本機 15 秒保存、前景 120 秒 progress-only flush 與 seek debounce。pause/switch/completion/lifecycle 走 priority flush；同 position/state 不重寫 SQLite；未送 Outbox 合併，已嘗試操作保留 opId/hash，收到 receipt 後重設同 stream 後續未送 payload 的 base revision。Preview 暫停正式進度。細節及當前驗收見 [WP-33.17](WP-33.17.md)。
- 本輪只做本機與 Emulator，未修改正式 Firebase Rules/Functions/資料，亦未執行現有帳號 Backfill。結果與未完成驗收見 [TEST_REPORT.md](TEST_REPORT.md) 與 [PROGRESS_HANDOFF.md](PROGRESS_HANDOFF.md)。

## 文件索引

- [PLAN.md](PLAN.md)：階段及退出條件。
- [ARCHITECTURE_AUDIT.md](ARCHITECTURE_AUDIT.md)：現有資料流及工具/環境狀態。
- [BENCHMARK_BASELINE.md](BENCHMARK_BASELINE.md)：變更前基準和量測界線。
- [ARCHITECTURE_DECISION.md](ARCHITECTURE_DECISION.md)：方案比較與待決選擇。
- [SYNC_PROTOCOL.md](SYNC_PROTOCOL.md)：同步協定草案。
- [DATA_CONSISTENCY.md](DATA_CONSISTENCY.md)：游標、套用及資料保留契約。
- [FAILURE_MATRIX.md](FAILURE_MATRIX.md)：跨裝置失敗案例及驗收狀態。
- [MIGRATION_PLAN.md](MIGRATION_PLAN.md)：相容、發布及回復規劃。
- [BENCHMARK_RESULTS.md](BENCHMARK_RESULTS.md)：最佳化路徑比較與量測限制。
- [TEST_REPORT.md](TEST_REPORT.md)：格式、分析、測試及平台狀態。
- [PROGRESS_HANDOFF.md](PROGRESS_HANDOFF.md)：分段進度與下一步。
- [FINAL_REVIEW.md](FINAL_REVIEW.md)：最終安全/發布審查；完成前保持草案。
- [WP-33.10.md](WP-33.10.md)：正式監控後的 Firestore 成本最佳化範圍、修正與限制。
- [WP-33.11.md](WP-33.11.md)：iPhone X Read Amplification 原始 Log 基線、HTTP 404 解讀、分類缺口及稽核結果。
- [WP-33.12.md](WP-33.12.md)：Account Catalog Snapshot schema、來源檔名相容性與合成尺寸 benchmark。
- [WP-33.17.md](WP-33.17.md)：播放進度本機/雲端節流、Outbox 合併與診斷驗收。
- [WP-33.13.md](WP-33.13.md)：transactional Catalog Projector/Journal V2 reducer 與 readiness gate；safe backfill 和大目錄 Storage publication 未完成。
- [WP-33.14.md](WP-33.14.md)：Flutter Snapshot bootstrap 正式 DI/runtime 接線及 SQLite atomic apply；Ready Emulator path 待驗。
- [WP-33.15.md](WP-33.15.md)：Sync State gate、sparse progress、direct payload delta 與 lazy hydration Runtime 接線；完整 Emulator scenarios 待驗。
- [WP-33.16.md](WP-33.16.md)：四平台建置和實測狀態；最終 Gate 未完成。
- [ACCOUNT_SNAPSHOT_ARCHITECTURE.md](ACCOUNT_SNAPSHOT_ARCHITECTURE.md)：目錄快照和獨立 Progress Snapshot 的提案契約。
- [SNAPSHOT_SCHEMA.md](SNAPSHOT_SCHEMA.md)：快照 v1 欄位、驗證規則與敏感內容排除項。
- [SNAPSHOT_SIZE_BENCHMARK.md](SNAPSHOT_SIZE_BENCHMARK.md)：合成資料尺寸、序列化與 Firestore 大小公式估算。

## 已確立範圍

沿用 Local-first、Drift/SQLite、Persistent Outbox、跨平台 Firebase REST、Storage SHA-256 驗證、Owner/Reader 權限與 WP-32.3.1 mutable Learning `current` 契約。正式專案 `english-learning-player-auth` 已部署本工作包的 Firestore Rules 與 8 個 journal Functions；既有 3 個 Functions 未變更。未執行教材 backfill、正式教材寫入/刪除或 App 發布。

增量模式首次同步完整建立本機基線，後續依 Firestore journal 拉取變更，並每 24 小時做一次持久化排程的完整對帳。平常 journal poll 維持既有 2–15 分鐘 catalog refresh 節奏；完整對帳時間記錄於 SQLite，App 重啟不會重置。`ELP_SYNC_DELTA_ENABLED` 在程式碼中預設開啟；可用 `--dart-define=ELP_SYNC_DELTA_ENABLED=false` 明確關閉。正式後端已部署，但尚未發布包含此預設值的 App。

舊完整路徑每次 catalog refresh 會拉取 Library Changes 與教材目錄，再逐筆檢查字幕、Learning current、進度，並全量下載 standalone SRT 清單；Learning current 在初次讀取和覆寫競態驗證中可能多次讀取，同 hash 的 Storage 位元組會命中本機快取。教材目錄本機投影目前在交易中刪除再重建。

## 目前限制

CodePilot MCP Gateway 可用，但指定 ELP checkout 尚未列入其核准專案；不能透過 CodePilot 驗證此 checkout 的工作樹或程式圖。已檢查公開 GitHub repository 作為遠端參照。CodePilot 固定容器 runner 回報 Docker CLI 可用但 daemon 未啟動，故該 runner 尚未執行。此限制不影響本機 Flutter/Dart 操作。

正式 Firestore Rules 與 8 個 Functions 已部署；本次 snapshot/progress projector 尚未啟用或安全 backfill。完整 Flutter regression、Emulator 限制和四平台 build 結果見 [TEST_REPORT.md](TEST_REPORT.md)。本機 Runtime 測試已觀察十輪 idle 每輪單一 Sync State GET；這不是 Emulator 或正式 billable-read 實測。Ready Snapshot 成功路徑、291/1,000/5,000 Emulator workload、Storage lazy-download/playback 與 iPhone 前後對照仍待完成；詳見 [WP-33.16.md](WP-33.16.md)、[BENCHMARK_RESULTS.md](BENCHMARK_RESULTS.md) 及 [FINAL_REVIEW.md](FINAL_REVIEW.md)。

## Word Bank Sync V2（2026-12-08）

- 共用 Sync State 的 wordBankV2Revision（舊 wordBankRevision 保持 0），wordBankReady 為正式啟用閘門；無變更不額外讀取單字庫。
- Word Bank / Context 變更由既有 trigger 交易式產生 V2 payload journal，保留 V1 journal；SQLite 合併保護 Pending，缺口使用 baseline 或必要時完整對帳。
- Snapshot 使用不可變 generation、manifest 與每片 700 KiB 安全預算；所有 chunks 成功後才發布 manifest 與 readiness。Catalogue epoch 變更不重設單字庫 revision。
- 上線順序：部署兩個新版 journal triggers / Rules / Indexes，確認 projector 已生效後以 tool/backfill_word_bank_snapshot.cjs 建立 baseline。新版 projector 即使未 Ready 仍產生增量，快照採一致讀取與 revision CAS；舊版 V2 客戶端繼續讀取 wordBankRevision=0，不會因新版單字庫變更中斷教材同步。
- 本機驗證：Flutter 28 passed；Node 26 passed / 1 skipped；Rules Emulator 20 passed；異動 Dart analyzer 無問題；Architecture Gate PASS_WITH_WARNINGS（0 blockers / 17 warnings）。尚未執行 production backfill、部署與多裝置實機驗收。
- 後續：舊 generation / journal retention、實際讀寫成本監控、context identity 與字幕修正後的 projection 更新。


### Phase 5 — Word Bank Data Compaction

- Reuse scheduledCatalogRetention at 04:00 Asia/Taipei; independent ELP_WORD_BANK_RETENTION_MODE defaults to off. Configure the existing explicit owner and preview before apply. Catalog retention retains its own mode.
- At 100 outstanding V2 revisions, publish a fresh immutable baseline using consistent canonical reads and revision CAS. No deletes on that invocation. Publication expires after one hour.
- Retain at least the newest 100 events and all events younger than 30 days. Only a contiguous, expired prefix covered by the active snapshot may be pruned.
- Reclaim non-current chunks only after 30 days from creation and at least 24 hours since the current manifest update. Validate active snapshot identities, entries and completeness in the same transaction as deletions. Limit event page to 200, old chunk page to 4 and estimated delete bytes to 4 MiB (including conservative index overhead). Proof is bounded to 32 active chunks; beyond this limit maintenance fails closed.
- Do not touch canonical wordBank/wordContexts, legacy journal, receipts, catalog/progress revisions or the shared epoch. A client missing old events uses the existing gap recovery; a stale baseline can fall back to canonical reads. Pending local edits remain protected.
- Phase 4.4 physical-device verification intentionally skipped at owner request. Production Phase 5 deployment and enabling apply require separate authorization. No production data is changed by implementation or preview.

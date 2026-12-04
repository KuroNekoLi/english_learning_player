# WP-33 — Incremental Cloud Sync & Data Consistency

狀態：增量同步核心與正式 Firebase 後端部署完成；整體仍有未完成的驗收，尚不能視為 production-ready。功能旗標已改為預設開啟；App 發布與裝置人工驗證尚未完成。本文件集把已觀察證據、量測數據、決策及未驗證條件分開記錄。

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

## 已確立範圍

沿用 Local-first、Drift/SQLite、Persistent Outbox、跨平台 Firebase REST、Storage SHA-256 驗證、Owner/Reader 權限與 WP-32.3.1 mutable Learning `current` 契約。正式專案 `english-learning-player-auth` 已部署本工作包的 Firestore Rules 與 8 個 journal Functions；既有 3 個 Functions 未變更。未執行教材 backfill、正式教材寫入/刪除或 App 發布。

增量模式首次同步完整建立本機基線，後續依 Firestore journal 拉取變更，並每 24 小時做一次持久化排程的完整對帳。平常 journal poll 維持既有 2–15 分鐘 catalog refresh 節奏；完整對帳時間記錄於 SQLite，App 重啟不會重置。`ELP_SYNC_DELTA_ENABLED` 在程式碼中預設開啟；可用 `--dart-define=ELP_SYNC_DELTA_ENABLED=false` 明確關閉。正式後端已部署，但尚未發布包含此預設值的 App。

舊完整路徑每次 catalog refresh 會拉取 Library Changes 與教材目錄，再逐筆檢查字幕、Learning current、進度，並全量下載 standalone SRT 清單；Learning current 在初次讀取和覆寫競態驗證中可能多次讀取，同 hash 的 Storage 位元組會命中本機快取。教材目錄本機投影目前在交易中刪除再重建。

## 目前限制

CodePilot MCP Gateway 可用，但指定 ELP checkout 尚未列入其核准專案；不能透過 CodePilot 驗證此 checkout 的工作樹或程式圖。已檢查公開 GitHub repository 作為遠端參照。CodePilot 固定容器 runner 回報 Docker CLI 可用但 daemon 未啟動，故該 runner 尚未執行。此限制不影響本機 Flutter/Dart 操作。

正式 Firestore Rules 與 8 個 Functions 已部署；正式索引定義仍為空。完整 Flutter regression 和四平台 build 結果見 [TEST_REPORT.md](TEST_REPORT.md)。已量測 100–10,000 合成目錄的 no-change Runtime Fake 情境；增量更新/刪除/子集合與 Emulator cost proxy、playback 驗收仍未完成；詳見 [BENCHMARK_RESULTS.md](BENCHMARK_RESULTS.md) 及 [FINAL_REVIEW.md](FINAL_REVIEW.md)。

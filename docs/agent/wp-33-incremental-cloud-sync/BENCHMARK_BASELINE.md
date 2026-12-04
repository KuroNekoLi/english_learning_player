# WP-33.0 — Benchmark Baseline

日期：2026-12-04。無正式 Firebase 連線/資料寫入。

## 可重複的 SQLite 基準

執行：

```sh
flutter test --no-pub --reporter expanded tool/wp33_catalog_baseline_benchmark_test.dart
```

Harness 使用 Drift `NativeDatabase.memory()` 和實際 `SqliteMaterialRepository.replaceCloudCatalog()`，每一規模 3 次獨立新 DB；schema 初始化在計時前完成，payload 是合成的。p95 採 nearest-rank；n=3 時等於最大樣本。量測是本機 catalog transaction，不包含網路、HTTP、Firebase reads、Storage、UI rebuild、啟動或播放時間。

| 教材數 | 已知 SQL 寫入 statement | 每教材 asset lookup | SQLite Replace 中位數 | p95 |
|---:|---:|---:|---:|---:|
| 100 | 402 | 100 | 24.420 ms | 53.664 ms |
| 500 | 2,002 | 500 | 76.582 ms | 84.403 ms |
| 1,000 | 4,002 | 1,000 | 126.807 ms | 156.373 ms |
| 5,000 | 20,002 | 5,000 | 658.139 ms | 1,026.155 ms |
| 10,000 | 40,002 | 10,000 | 977.985 ms | 1,017.493 ms |

每個規模三筆原始毫秒值（供重算）：100 `[20.326, 24.420, 53.664]`；500 `[76.520, 76.582, 84.403]`；1,000 `[107.584, 126.807, 156.373]`；5,000 `[511.821, 658.139, 1,026.155]`；10,000 `[864.537, 977.985, 1,017.493]`。數據為此 macOS host 上 SQLite in-memory repository 測量；排程、系統負載與 SQLite statement tracing 未受控，請用同一 harness 比較變更前後而不要當成裝置 SLA。

目前可由程式路徑推導但不是網路量測：完整 `materials` 查詢每頁最多 100 筆；每教材還單獨發出字幕 tracks collection list、Learning current get 和 progress get。這是請求形狀的靜態分析，不代表文件 read 數或 Emulator 統計。SQLite benchmark 中的 known statements 是按生產程式可見 DML/lookup 數計算，不是 drift query logger 的實際攔截計數。

## 測試基線

`flutter test --no-pub --reporter expanded`：612 passed、5 skipped、0 failed（WP-33 基準 harness 新增前執行）。沒有執行 `flutter analyze`、全平台 build 或 Emulator rules tests 作為本節 baseline。測試中有 5 個既有跳過案例；完整 stdout 不保留，命令與摘要由本次執行取得。

## Fake REST / Production Runtime 基準

執行：

```sh
flutter test --no-pub --reporter expanded tool/wp33_sync_baseline_benchmark_test.dart
```

呼叫實際 `FirebaseSyncRuntime.refresh()`、Firestore REST clients、Drift repository 與 SQLite；Firestore responses 由 in-process Fake 提供。測試只含 materials metadata；library/subtitle/standalone collections 空、Learning 和 progress 文件回 404，無任何 Storage 內容。計時單次/規模，process RSS 是測量時的當前值，非峰值。Fake 計數不等於 Firestore 計費 reads，回應 bytes 不包含 TLS/HTTP framing。

| 教材數 | HTTP GET | 材料文件 | 空子集合查詢 | 404 document GET | Fake JSON bytes | 首個目錄 (ms) | 全刷新 (ms) | 當下 RSS |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 100 | 303 | 100 | 102 | 200 | 80,885 | 104.812 | 360.541 | 203,603,968 B |
| 500 | 1,507 | 500 | 502 | 1,000 | 407,433 | 144.515 | 964.174 | 202,145,792 B |
| 1,000 | 3,012 | 1,000 | 1,002 | 2,000 | 815,622 | 189.025 | 1,329.148 | 204,668,928 B |
| 5,000 | 15,052 | 5,000 | 5,002 | 10,000 | 4,109,142 | 644.239 | 5,701.702 | 171,048,960 B |
| 10,000 | 30,102 | 10,000 | 10,002 | 20,000 | 8,226,046 | 1,255.489 | 11,123.709 | 174,718,976 B |

每個 catalog page 最多 100 筆；每份教材有一個 subtitle collection GET 及兩個不存在的 Learning/progress document GET。空子集合另含一次 libraryChanges 與一次 standalone subtitle 查詢。Storage request/bytes 為 0；GET request body bytes 為 0。Fake request count 可重現，但不推論 Firestore billing reads。量測限單次、in-process、SQLite memory，p95/peak memory/真實 HTTP latency 未量。

## 尚未量測

以 Emulator 取得的 100–10,000 scale document read/write 計費代理數、Storage request/bytes、上下載 bytes、SQLite statement trace count、首次播放、峰值記憶體、各類單項變更案例。現有 Auth/Firestore/Storage/Functions Emulator tests 已通過，但只是既有小量整合場景，不是規模 benchmark。不可將 Emulator 估值套用到正式帳單；也不可將 synthetic SQLite wall time推論成裝置資料庫性能。

## iPhone X Read Amplification baseline（WP-33.11）

使用者提供的完整 Xcode Log 已作為真機 baseline；逐類別狀態、HTTP headers/body latency 分布、documents returned、run ID、404 解讀及診斷限制見 [WP-33.11.md](WP-33.11.md)。Startup run `222bad0d` 在 91,267 ms 後失敗：1,167 HTTP requests，其中 Firestore 類別 1,153、`firebase_api` 12、Storage subtitle GET 2。舊分類下 materials-related 為 853 requests / 1,456 documents / 12 HTTP 404；progress 為 293 requests / 11 documents / 282 HTTP 404。這是 HTTP/解碼統計，不能當作 billable reads。

同一份 Log 的後續 `cfed1c24` 已進入 `delta`，共 8 journal queries / 9 events、2 word-context reads，沒有 material reads 或 hydration；該 run 自身仍回報 `other_sync_error`。這證明不能把所有 automatic polls 都說成重跑 initial-full。

舊版 request trace 沒有 per-request ID，故每一個 status/header latency 可計數，但無法在併發下可靠配對每一 request 與 body latency/document count。WP-33.11 新增 request ID 與 per-request document diagnostics；重新執行 iPhone 測試前，真機 Before/After 尚無新版本數據。單次 404 對 optional Firestore document 代表不存在；progress 應是 sparse data，不能逐教材 GET 以確認空文件。Sparse Progress Snapshot 尚待實作。

# WP-33.8 — Benchmark Results

日期：2026-12-04。Baseline 的 Fake REST、SQLite 數值見 [BENCHMARK_BASELINE.md](BENCHMARK_BASELINE.md)。本節的「delta 無變更」是由已實作 Runtime 分支與 8 個 scopes 推得的結構性計數，**不是一次執行所得的 benchmark**；因缺少短小 Runtime harness，尚無可誠實填入的 delta latency / bytes / SQL trace。

## 已量測基線與 delta 結構性比較

| 教材數 | Full Runtime Fake requests（已量測） | 已初始化 Delta 無變更 journal query pages（程式路徑） | Delta journal docs returned / material reads | request 數變化（推算） | 本機 catalog write |
|---:|---:|---:|---:|---:|---:|
| 100 | 303 | 8 | 0 / 0 | -97.36% | 0（無 catalog event） |
| 500 | 1,507 | 8 | 0 / 0 | -99.47% | 0（無 catalog event） |
| 1,000 | 3,012 | 8 | 0 / 0 | -99.73% | 0（無 catalog event） |
| 5,000 | 15,052 | 8 | 0 / 0 | -99.95% | 0（無 catalog event） |
| 10,000 | 30,102 | 8 | 0 / 0 | -99.97% | 0（無 catalog event） |

算法：8 個 entity scopes（materials、subtitles、learning、progress、library、standaloneSubtitles、wordBank、wordContexts）各至少呼叫一次 `runQuery`；若完全無事件，每個 scope 回空頁，Runtime 不重讀材料、不呼叫 Storage、不 upsert catalog。百分比僅比較既有 baseline 中 `FirebaseSyncRuntime.refresh()` Fake HTTP request 數與上述 query 數；不是 Firestore billable reads 的節省比例，也不是有效網路 latency / bytes 測量。首次 delta initialization 會跑舊 full path，並不適用本表。

## 已知目標與證據界線

- 無變更時逐份材料 metadata 文件取得數：baseline 每份 1 份 Fake 文件；delta 空 feed 預期為 0 份 material document read，結構上為 100% 減少。這是 95% 目標的 call-path 推論，尚無 Runtime Fake assertion。
- Firestore 的空查詢計費、索引讀取及實際 Emulator usage 尚未記錄；不得由 8 個 REST 呼叫推斷僅 8 次 billable reads。
- 少量新增/更新/刪除、獨立字幕或 Learning 事件：每個 event 會重讀權威 entity/collection，重複 hydration key 在 pass 內合併。事件級實測及 Storage/cache/SQLite 數量未知。
- SQLite no-op 避免單筆 catalog DML 已由 `cloud_catalog_delta_test.dart` 測試；沒有在 100–10,000 個 catalog 規模下執行 delta Runtime 比較。
- 不能宣稱完成使用者要求的 before/after 效能驗收。尚缺 delta 100–10k 真正可重複 benchmark harness、emulator scale、Read/Write billing proxy、Storage 次數/bytes、SQLite statements、first catalog/playback、peak RSS、播放期間同步。

## 執行驗證

- Full suite: `flutter test --no-pub --reporter expanded` — **627 passed, 5 skipped, 0 failed**。
- `flutter analyze --no-pub` — **0 issues**。
- Functions / Rules Emulator: WP-33.3 曾通過 `npm run test:firebase`（25 Node + 5 Flutter tests）；WP-33.7 的 Dart-only diagnostics 尚未改 Functions/Rules。
- Browser/native builds 與真機測試未執行；Firebase Emulator 規模化成本和正式帳單皆未驗證。

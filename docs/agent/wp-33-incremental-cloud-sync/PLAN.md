# WP-33 執行計畫

| 階段 | 狀態 | 退出條件 |
|---|---|---|
| WP-33.0 稽核與基線 | 完成（有量測限制） | 資料流、全套/Rules Emulator 基線、100–10,000 SQLite/Fake 基準已記錄；Emulator 規模化讀取成本、首播及 peak RSS 未量測，作為明確限制帶入後續 WP。 |
| WP-33.1 架構研究 | 完成（ADR accepted） | A–F 比較及 Fake/SQLite 證據；選定 Firestore trigger journal + REST delta pull + reconciliation。後端部署狀態見 WP-33.9 與 TEST_REPORT。 |
| WP-33.2 狀態與游標 | 完成（本機 SQLite） | v27 scoped cursor/inbox/state/reconciliation time；apply + acknowledgement + cursor 原子交易；重播、回滾、逆序與 v24/v26 migration 保留測試通過。 |
| WP-33.3 目錄增量 | 完成（驗收有保留項） | 已新增 Admin trigger journal 和 REST `runQuery` transport、單筆目錄 upsert/delete、feature flag；Rules/Functions Emulator 與 authenticated scoped REST query 通過。Fake Runtime 覆蓋 no-change/material create/失敗重播；大量分頁與其他 entity hydration 仍待補。 |
| WP-33.4 Hydration | 部分完成 | 變更事件按教材/集合合併 hydration；播放啟動仍直接驗證當前字幕與進度。未實作瀏覽器可見項 P1 / 近期項 P2 排程；範圍與限制見 TEST_REPORT。 |
| WP-33.5 排程 | 部分完成 | journal/catalog refresh 維持閒置退避（2→最多 15 分鐘）；已加 SQLite 持久化 24 小時完整 reconciliation，Runtime 測試到期切換及下次恢復 delta。Outbox 新增不是即時通知，等待自調整本機佇列輪詢。 |
| WP-33.6 一致性 | 部分完成 | 完成 failure matrix 及 tombstone/cursor/trigger 恢復說明；以既有 Outbox、Learning current 與 scope 防護為基礎。跨裝置、強制終止、混版及播放中故障注入仍未完成。 |
| WP-33.7 診斷 | 傳輸追蹤已補；裝置驗收待辦 | Debug run trace 記錄來源與耗時；共用 Firebase HTTP 記錄正規化 API 類別、方向、請求/回應 bytes、HTTP 狀態與完成耗時；iOS/Android 系統背景影音下載記錄開始、進度、完成/失敗與本機快取落地。UID、文件/教材 ID、路徑、字幕/JSON 內容、token、完整 URL 與 signed URL 均不輸出。真機日誌完整性和資料分類仍由使用者重建後驗證。 |
| WP-33.8 回歸與效能 | 部分完成 | Full Flutter regression 636 passed/5 skipped、分析、Functions/Rules Emulator 與四平台 build 證據記錄。delta Runtime Fake no-change 量到 100–10k，每輪固定 8 requests/0 SQLite row changes。其他 delta event workload、Emulator 成本與裝置驗收未完成。 |
| WP-33.9 遷移與審查 | 後端部署完成；App release readiness 未通過 | 已實作 v26→v27 migration、24 小時持久化對帳；authenticated Emulator REST query 通過。正式 Rules 與 8 個 journal Functions 已部署，未新增索引或回填教材。Runtime delta 大量分頁/其他 entity、成本/播放指標及裝置驗收等 release blockers 未清。 |
| WP-33.10 Firestore 成本最佳化 | 重複 baseline 修正完成；真機/正式成本驗證待辦 | 增量 journal 改為單文件單字庫 hydration；手動同步只在 bootstrap/到期時列舉 wordBank；baseline 捕捉 pre-snapshot high-water，完整 hydration 失敗採一小時 retry backoff。正式版本歸因、實際每日用量與每日 10,000 讀取目標仍待發布及 Cloud Monitoring 驗證。 |
| WP-33.11 Read Amplification Audit | 稽核與舊版 iPhone baseline 記錄完成；根因與新版真機對照待辦 | Run `222bad0d` 的 282 progress 404 已確認為文件不存在；舊 `material_catalog` 標籤無法拆分子集合；後續 `cfed1c24` 已進 delta。新增 request ID、細分類與 `missingDocuments` diagnostics；startup `other_sync_error` 根因未由原 Log 證實。見 [WP-33.11](WP-33.11.md)。 |
| WP-33.12 Account Catalog Snapshot Contract | schema v1、synthetic size benchmark、Firestore GET adapter 完成；projector/SQLite atomic importer 待辦 | 定義 manifest-only catalog、每欄 LibraryChange revision/opId、tombstones 及 nullable `sourceFileName`；291/500 fixtures <700 KiB、1k >700 KiB、2k/5k 超過 1 MiB。Cloud snapshot 實際文件尺寸、Storage pointer fallback 與 Drift import 尚未驗證。見 [WP-33.12](WP-33.12.md)。 |
| WP-33.13 Snapshot Projector, Journal V2 & Backfill | reducer/projector 與 transaction fake 完成；safe backfill、Storage fallback、trigger emulator acceptance 未完成；Functions flags 預設關閉 | Projector 將 snapshot/state/直接 payload v2 event/receipt 放在單一 transaction；duplicate dedupe、field revision、manifest-only payload 與 hard limit 有 Node 測試。尚未驗證 source event ordering/backfill boundary，故不得啟用。見 [WP-33.13](WP-33.13.md)。 |
| WP-33.14 Flutter Snapshot Bootstrap | Firestore snapshot/state transport 完成；Runtime gate、SQLite apply/cursor atomic transaction 待辦 | 每個 transport 對一份文件發一次 owner-scoped GET，並測試結構化 decode、帳號隔離、not-ready。`initial_full` 目前仍沿用既有 full path。見 [WP-33.14](WP-33.14.md)。 |
| WP-33.15 Delta Payload, Sync State & Lazy Hydration | server progress sparse reducer/projector 與 state transport 完成；projector 預設關閉，client delta/state gate 未接線 | Progress snapshot 只放已存在 canonical records 並與 progressRevision 分離；Sync State schema transport 已測。無 snapshot trigger Emulator 驗證、無內容 lazy hydration 回歸或 Storage fallback。見 [WP-33.15](WP-33.15.md)。 |
| WP-33.16 Cross-platform Verification | 未完成 | Flutter full test/analysis/format、Functions/Rules Emulator regression 已跑；Android/iOS/macOS/Web 新版 build、iPhone 新舊 Log Before/After、播放期與 Browser acceptance 尚未執行。見 [WP-33.16](WP-33.16.md)。 |

## 工作規則

先完成 WP-33.0 baseline，再批准技術方向與資料契約，最後依賴順序逐步實作。每個獨立完成的 WP 更新證據並以 Conventional Commit（繁體中文摘要）提交；部署與 push 依使用者明確授權執行。規格衝突記入 `docs/12-decisions-and-risks.md`，不自行擴大產品範圍。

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
| WP-33.7 診斷 | 部分完成 | 增加 Debug 聚合 run trace（runId/trigger/mode/cursor timestamp/journal pages/events/hydration/ACK/duration/safe failure）。Firestore 全部讀寫、Storage/cache、retry、catalog 與 playback 指標尚未完整接線。 |
| WP-33.8 回歸與效能 | 部分完成 | Full Flutter regression 636 passed/5 skipped、分析、Functions/Rules Emulator 與四平台 build 證據記錄。delta Runtime Fake no-change 量到 100–10k，每輪固定 8 requests/0 SQLite row changes。其他 delta event workload、Emulator 成本與裝置驗收未完成。 |
| WP-33.9 遷移與審查 | 後端部署完成；App release readiness 未通過 | 已實作 v26→v27 migration、24 小時持久化對帳；authenticated Emulator REST query 通過。正式 Rules 與 8 個 journal Functions 已部署，未新增索引或回填教材。Runtime delta 大量分頁/其他 entity、成本/播放指標及裝置驗收等 release blockers 未清。 |
| WP-33.10 Firestore 成本最佳化 | 核心修正完成；正式成本驗證待辦 | 增量 journal 改為單文件單字庫 hydration；單字庫 bootstrap/reconcile 狀態與 catalog scopes 分離；Debug 診斷列出 wordBank / wordContexts 文件數。正式版本歸因、實際每日用量與每日 10,000 讀取目標仍待發布及 Cloud Monitoring 驗證。 |

## 工作規則

先完成 WP-33.0 baseline，再批准技術方向與資料契約，最後依賴順序逐步實作。每個獨立完成的 WP 更新證據並以 Conventional Commit（繁體中文摘要）提交；部署與 push 依使用者明確授權執行。規格衝突記入 `docs/12-decisions-and-risks.md`，不自行擴大產品範圍。

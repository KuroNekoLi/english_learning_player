# WP-33 執行計畫

| 階段 | 狀態 | 退出條件 |
|---|---|---|
| WP-33.0 稽核與基線 | 完成（有量測限制） | 資料流、全套/Rules Emulator 基線、100–10,000 SQLite/Fake 基準已記錄；Emulator 規模化讀取成本、首播及 peak RSS 未量測，作為明確限制帶入後續 WP。 |
| WP-33.1 架構研究 | 完成（ADR accepted，限本機/Emulator） | A–F 比較及 Fake/SQLite 證據；選定 Firestore trigger journal + REST delta pull + reconciliation。正式 rollout 未核准/未執行。 |
| WP-33.2 狀態與游標 | 完成（本機 SQLite） | v26 scoped cursor/inbox/state；apply + acknowledgement + cursor 原子交易；重播、回滾、逆序及舊 schema 保留遷移測試通過。全套回歸首次發現舊測試硬編碼 schema 24，更新至現版；WP-33.8 再跑全套。 |
| WP-33.3 目錄增量 | 完成（驗收有保留項） | 已新增 Admin trigger journal 和 REST `runQuery` transport、單筆目錄 upsert/delete、feature flag；Rules/Functions Emulator 通過。Runtime delta E2E、分頁失敗注入仍待 WP-33.8。 |
| WP-33.4 Hydration | 部分完成 | 變更事件按教材/集合合併 hydration；播放啟動仍直接驗證當前字幕與進度。未實作瀏覽器可見項 P1 / 近期項 P2 排程；範圍與限制見 TEST_REPORT。 |
| WP-33.5 排程 | 部分完成 | 已有啟動/opt-in/resume/網路恢復觸發、閒置退避（5 秒→最多 5 分鐘）、reconciliation（2→最多 15 分鐘）及抖動；Outbox 新增不是即時通知，等待自調整本機佇列輪詢。 |
| WP-33.6 一致性 | 部分完成 | 完成 failure matrix 及 tombstone/cursor/trigger 恢復說明；以既有 Outbox、Learning current 與 scope 防護為基礎。跨裝置、強制終止、混版及播放中故障注入仍未完成。 |
| WP-33.7 診斷 | 部分完成 | 增加 Debug 聚合 run trace（runId/trigger/mode/cursor timestamp/journal pages/events/hydration/ACK/duration/safe failure）。Firestore 全部讀寫、Storage/cache、retry、catalog 與 playback 指標尚未完整接線。 |
| WP-33.8 回歸與效能 | 部分完成 | Full Flutter regression 627 passed / 5 skipped、分析 0 issues；baseline 已有 100–10k Fake/SQLite。delta 無變更數字目前只有 8-query code-path 推算，未完成 Runtime benchmark / Emulator 成本及跨平台 build。 |
| WP-33.9 遷移與審查 | 待決策 | Feature flag/fallback/backfill/index/rollback 設計；正式雲端動作保留人工授權。 |

## 工作規則

先完成 WP-33.0 baseline，再批准技術方向與資料契約，最後依賴順序逐步實作。每個獨立完成的 WP 更新證據並以 Conventional Commit（繁體中文摘要）提交；不 push、不部署。規格衝突記入 `docs/12-decisions-and-risks.md`，不自行擴大產品範圍。

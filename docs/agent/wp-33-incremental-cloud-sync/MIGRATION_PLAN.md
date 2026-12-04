# WP-33.9 — Migration, Rollout and Rollback Plan

狀態：設計完成、部署尚未授權。所有驗收停留於本機/Emulator，正式 Firebase 未改動。

## 相容性順序

1. **維持 legacy client**：`ELP_SYNC_DELTA_ENABLED` 預設 `false`；既有完整目錄路徑不變。舊客戶端繼續讀現有 collections，不需知道 `syncChanges`。
2. **部署前驗證**：先用隔離 Firebase project/Emulator 驗證 Firestore Rules、Functions v2 Node 22、Admin trigger 權限及 REST `runQuery` 所需索引。不得直接部署正式環境。
3. **資料模型**：新 client 本機 SQLite v27 提供 scope 隔離的 cursor、inbox、bootstrap state 與週期對帳時間；v26→v27 migration 只新增 nullable 欄位，不回寫或刪除 outbox、教材、使用者學習資料。
4. **Journal 啟用**：所有 client/Admin/CodePilot writer 都依賴 Firestore document-write trigger；Functions at-least-once/亂序，以 deterministic event ID + transaction 去重。舊資料不會追溯產生 journal。
5. **Delta session**：首次啟用先執行現有完整 refresh，再把每個 scope 標記 initialized；之後讀 journal，按 event 成功 hydration 後原子 ACK/cursor。每 24 小時在下一個 catalog refresh 執行完整 reconciliation，做為漏事件修復；失敗時不推進對帳時間。
6. **逐步啟用**：需先在隔離 project/測試帳號做 shadow comparison，再由小比例帳號開啟旗標。量測 journal 延遲、event/inbox 數量、重試、catalog 差異、讀取量及播放指標後才考慮擴大。當前尚無 remote feature-flag service 或 shadow runner。

## Backfill、索引與成本

- 不要求既有材料一次性 backfill：初次完整 refresh 建立 local baseline，之後新寫入會觸發 journal。若未來需要 server-side compaction/時間界線，先對合成資料驗證，再作分頁、可重跑、有 checkpoint 的隔離 backfill。
- 不建立全域 revision counter；無 hot-document 序列器。
- Emulator 的 index error 與正式 index diff 必須在部署前人工審閱。不得以自動生成索引直接部署。
- 整批 Storage/Firebase write、正式教材回填、資料刪除、Rules/Functions/Indexes 部署及正式 release 需要另行授權。本任務沒有執行上述動作。

## 回退程序

1. 關閉 delta feature flag，客戶端回到既有完整 pull；保留 local cursor/inbox 供除錯，不讓 legacy code 讀取它們。
2. 如 journal query/trigger 出錯，先停止逐步擴大，修正規則或程式後在 Emulator 重驗；若已造成客戶端狀態差異，執行 full reconciliation 重建 cloud catalog projection。
3. 不刪 journal、cursor、使用者資料或 Storage object 作為回退手段。保留向下相容欄位，等待確認不再需要後另立授權工作包處理清理。
4. 回退後比較新舊 projection、Outbox 健康、字幕/Learning hash、播放 progress，以及 Owner/Reader 權限。每一平台均需記錄版本/flag 狀態。

## 上線門檻

- Runtime delta pagination/hydration/replay E2E、trigger 延遲與失敗注入、跨帳號切換、舊版混跑、全套回歸與 4 平台構建通過。
- 100–10,000 Fake benchmark 及隔離 Emulator 成本數據分開記錄；不得把 Fake operation 數稱為 Firestore billable reads。
- Release/rollback owner、正式 index/rules/functions diff、回填規模/配額、監控告警及緊急關閉旗標方式全部核對。
- 對正式 Firebase 的每項外部副作用另取得明確使用者授權。

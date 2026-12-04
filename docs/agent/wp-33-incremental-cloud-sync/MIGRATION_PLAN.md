# WP-33.9 — Migration, Rollout and Rollback Plan

狀態：正式後端部署完成；App 發布與裝置驗收待完成。部署目標為 `english-learning-player-auth`。

## 相容性順序

1. **維持 legacy client**：`ELP_SYNC_DELTA_ENABLED` 在最新程式碼預設 `true`，並可透過 `--dart-define=ELP_SYNC_DELTA_ENABLED=false` 關閉；既有完整目錄路徑仍存在。舊客戶端繼續讀現有 collections，不需知道 `syncChanges`。
2. **後端部署**：正式 Firestore Rules 與 8 個 WP-33 Functions v2 Node 22 triggers 已部署；既有 3 個 Functions 未變更。正式索引定義為空，無新增複合索引。Rules/Functions 與 authenticated scoped REST query 已通過 Emulator 驗證。
3. **資料模型**：新 client 本機 SQLite v27 提供 scope 隔離的 cursor、inbox、bootstrap state 與週期對帳時間；v26→v27 migration 只新增 nullable 欄位，不回寫或刪除 outbox、教材、使用者學習資料。
4. **Journal 啟用**：所有 client/Admin/CodePilot writer 都依賴 Firestore document-write trigger；Functions at-least-once/亂序，以 deterministic event ID + transaction 去重。舊資料不會追溯產生 journal。
5. **Delta session**：首次啟用先執行現有完整 refresh，再把每個 scope 標記 initialized；之後讀 journal，按 event 成功 hydration 後原子 ACK/cursor。每 24 小時在下一個 catalog refresh 執行完整 reconciliation，做為漏事件修復；失敗時不推進對帳時間。
6. **用戶端發布**：後端先行部署完成。最新程式碼預設使用增量同步；發布前仍需補足更新/刪除/子集合/分頁與跨裝置、播放驗收，並確認緊急回退可透過 `ELP_SYNC_DELTA_ENABLED=false` 建置。

## Backfill、索引與成本

- 不要求既有材料一次性 backfill：初次完整 refresh 建立 local baseline，之後新寫入會觸發 journal。若未來需要 server-side compaction/時間界線，先對合成資料驗證，再作分頁、可重跑、有 checkpoint 的隔離 backfill。
- 不建立全域 revision counter；無 hot-document 序列器。
- Emulator 的 index error 與正式 index diff 已審閱；Firebase CLI 回報正式索引定義仍為空，沒有部署新增索引。
- 本次已依使用者指示部署 Firestore Rules/Indexes 與 WP-33 Functions。未執行整批 Storage/Firebase write、教材回填、資料刪除或 App release。

## 回退程序

1. 關閉 delta feature flag，客戶端回到既有完整 pull；保留 local cursor/inbox 供除錯，不讓 legacy code 讀取它們。
2. 如 journal query/trigger 出錯，先停止逐步擴大，修正規則或程式後在 Emulator 重驗；若已造成客戶端狀態差異，執行 full reconciliation 重建 cloud catalog projection。
3. 不刪 journal、cursor、使用者資料或 Storage object 作為回退手段。保留向下相容欄位，等待確認不再需要後另立授權工作包處理清理。
4. 回退後比較新舊 projection、Outbox 健康、字幕/Learning hash、播放 progress，以及 Owner/Reader 權限。每一平台均需記錄版本/flag 狀態。

## 上線門檻

- Runtime delta pagination/hydration/replay E2E、trigger 延遲與失敗注入、跨帳號切換、舊版混跑、全套回歸與 4 平台構建通過。
- 100–10,000 Fake benchmark 及隔離 Emulator 成本數據分開記錄；不得把 Fake operation 數稱為 Firestore billable reads。
- Release/rollback owner、正式 index/rules/functions diff、回填規模/配額、監控告警及緊急關閉旗標方式全部核對。
- 正式後端部署已獲使用者明確指示；後續 backfill、資料刪除或其他正式副作用仍需另行授權。

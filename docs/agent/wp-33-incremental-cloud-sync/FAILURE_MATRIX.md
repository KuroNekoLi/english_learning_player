# WP-33 — Failure Matrix

狀態：初始威脅/失敗案例盤點；尚未作本工作包測試。

| 案例 | 必須保證 | 證據狀態 |
|---|---|---|
| Mac 上傳後 iPhone 收新版 | 新 manifest 通知/查詢能讓 owner reader 同步；hash 驗證 | 待 Emulator/雙裝置 |
| Web 改分類、Android 收新版 | Library Change delta 及墓碑投影一致 | 待測 |
| 同教材並行上傳 | precondition/conflict 可重試；不靜默覆蓋 | WP-32.3.1 只涵蓋 Learning current 部分；擴大待測 |
| 離線修改後復原 | Outbox 先本機持久化，身份/consent 復核後冪等派送 | 既有工作包有測試；WP33 regression pending |
| 遠端刪除、本機舊版仍在 | tombstone 應用，歷史、收藏、進度保留 | 待設計/測試 |
| 同步途中終止 | cursor 不先於 transaction 推進；頁面重放 | 待新增測試 |
| Storage 成功、Firestore 失敗 | 未發布物件不可成為可見 current；Outbox retry/reconcile | WP-32.3.1 Learning 有限制紀錄；目錄發布待測 |
| manifest hash 與 Storage 不同 | 拒絕啟用/下載，安全重試並診斷 | 既有 Learning/Subtitle 驗證；WP33 全面回歸待測 |
| Learning JSON 與字幕版本不同 | pending，要求 revalidate，不蓋過本機未送修改 | WP-32.3.1 驗收；增量回歸待測 |
| 舊 Outbox/Cursor | protocol version gate，fallback full reconciliation | 待設計 |
| Owner/Reader | Reader 只讀，Rules 邊界保留 | 既有 Rules 測試；新 entity 待加 |
| 同步途中切帳號/重啟 | 取消舊 pass；新 scope 不載入舊 cursor | 既有 account isolation；WP33 failure injection 待測 |
| 舊版與新版 App 並存 | 新欄位向下相容；legacy client 仍可 full pull | 待 migration plan |
| CodePilot 發布同時發生 | idempotent journal/trigger；不遺漏子集合更新 | CodePilot ELP project 未註冊，待核准環境/Emulator |
| Audio stream 時同步 | bounded concurrency/priority 不搶播放網路；無 seek | 待 instrumentation/測試 |

不把已存在於舊工作包的局部測試直接標為 WP-33 通過。

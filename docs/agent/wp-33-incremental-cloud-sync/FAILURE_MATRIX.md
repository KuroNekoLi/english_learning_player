# WP-33 — Cross-device Failure Matrix

截至 2026-12-04。此表區分目前協定的恢復設計與本次直接驗證；舊工作包測試不自動等同 WP-33 驗收。

| 情境 | 預期處理 / 保證 | 證據與狀態 |
|---|---|---|
| Mac 上傳後 iPhone 取新版 | Outbox 發布 manifest 後 journal 觸發；Reader 拉取 delta，逐筆按 hash 驗證媒體/字幕/Learning | Owner/Reader journal Rules、Admin write→trigger 在 Emulator PASS；跨原生雙裝置 BLOCKED（未有實機） |
| Web 改分類、Android 取新版 | library change 事件後使用既有分類 pull/墓碑投影；舊客戶端仍 full pull | Rules/trigger 基礎 PASS；跨 Web/Android 執行 BLOCKED |
| 同教材並行上傳 | 使用既有 precondition/conflict 機制；不能靜默覆寫 | Learning current 的 WP-32.3.1 合約保留；擴及 audio/字幕並行競爭未驗證 |
| 離線修改後重連 | 本機 Outbox 持久化；連線恢復喚醒排程，重試沿用原 operation ID / hash | Outbox 舊測試存在；WP-33 網路切換未注入測試。重複 trigger writer 去重 Node test PASS |
| 遠端刪除而本機仍有舊資料 | material tombstone 僅移除 cloud catalog membership；保留使用者進度/學習資料及本機媒體 | 單筆刪除冪等及不影響其他教材 repo test PASS；外部內容 tombstone 傳播 Runtime E2E 未驗證 |
| 同步途中終止 | inbox event 可重放；只有應用後 ACK/cursor 才前進 | SQLite apply 失敗 rollback、重放、逆序測試 PASS；程序強制終止測試未做 |
| Storage 成功但 Firestore 發布失敗 | Outbox 保留並重試；Storage orphan 不應成為可見 current | 既有 publisher/Outbox 局部測試；WP-33 端到端故障注入未做 |
| Firestore manifest 與 Storage hash 不符 | 驗證失敗，不以未驗證 bytes 覆蓋本機快取；保留錯誤供重試 | 既有 hash 驗證路徑；本次 delta hash 不一致故障注入未做 |
| Learning JSON 與 SRT 版本不一致 | 維持 WP-32.3.1 mutable current / pending 驗證契約；不把 JSON 設為 immutable revision | 契約文件保留；delta 事件交錯測試未做 |
| Outbox 工作過期/重複 | 原有 lease、retry、opId/hash 冪等邏輯處理；delta journal deterministic event id 去重 | Journal writer 重試去重 Node PASS；過期 Outbox + trigger 組合未測 |
| Cursor 遺失、scope 改變或 protocol 不符 | 新 scope 不重用舊 cursor；首次增量啟用執行 full refresh/初始化；保留低頻 full reconciliation | v26 scope 隔離/migration PASS；Runtime cursor loss fallback 故障注入未完成 |
| Owner / Reader 權限 | Reader 可讀 delta、不可寫；非授權 UID 不可讀；客戶端不能寫 journal | Firestore Emulator Rules tests PASS（Owner/Reader/other/clients） |
| 同步途中切帳號 / App 重啟 | Account UID、cloud owner、project、entity、protocol 隔離；舊 account pass 不得提交到新 scope | Cursor scope 隔離與既有 account guards；Runtime 中途切帳號注入未完成 |
| 新舊版 App 並存 | 舊版仍讀原資料路徑；新版需部署兼容 Rules/Functions；不要求舊版認識 journal | Rules/Functions 已部署；source flag default-on；混版 Emulator matrix 未跑 |
| CodePilot 外部發布與 App 上傳同時發生 | 所有 Firestore document writers 共用 trigger；事件可亂序/重送，client 以完整 document path 排序且重讀 authoritative document | Emulator Admin 直接寫入 journal trigger PASS，等價於直接 Firestore writer；CodePilot 工具需 project registration/approval，尚未直接驗證 |
| 音訊播放期間同步 | Playback descriptor/stream 不因 delta hydration 變更位置；播放開啟時仍立即讀取字幕/Learning/進度 | 既有播放路徑保留；沒有播放中併發/網路連續性測量，效能影響 UNKNOWN |

## 已知恢復邊界

- Firestore source document write 與 Cloud Function journal append 並非同一交易。Functions at-least-once、可能亂序；以 deterministic event ID + transaction create-only 去重，並保留 full reconciliation 修復延遲/漏事件。
- Cursor 只在 inbox event hydration 成功後推進。遠端讀取與 domain repository 寫入可能分開提交；若 ACK 前當機，事件重放，下載/merge 路徑必須冪等。
- Full reconciliation、Functions 部署、Rules/Indexes 變更、正式 backfill 和跨真機/瀏覽器測試仍是正式 rollout 前置條件。

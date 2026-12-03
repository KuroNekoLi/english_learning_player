# WP-33.1 — Architecture Decision

狀態：待決策。WP-33.0 baseline 尚未涵蓋 Firebase Emulator 的逐請求/逐文件讀取與網路 bytes，因此現在不宣告選定 delta protocol；依任務要求先不更改同步行為。

## 評估摘要

| 方案 | 一致性與刪除 | REST/外部發布 | 成本與風險 | 目前判斷 |
|---|---|---|---|---|
| A Full Catalog Polling | 以完整掃描發現新增/更新，刪除只可由缺席偵測；子集合仍需 hydration。 | 完全相容現況。 | O(N) reads/局部請求；簡單但 10k 擴展昂貴。 | baseline 對照。 |
| B `updatedAt` + cursor | 需單調可排序的服務端欄位、穩定 tie-breaker；刪除需 tombstone。 | App/CodePilot/所有 writer 都必須維持欄位；client clock 不可信。 | 讀取 O(K)；缺欄位回補複雜。 | 若不覆蓋子集合，不足。 |
| C Monotonic revision | 可表達 entity delta/tombstone，但全域遞增值要有可靠分配及原子發布。 | 所有 writer 改寫 protocol；直接發布工具須參與。 | 單一 revision doc 可能 contention/hotspot；跨 Storage+Firestore 原子性缺失。 | 暫不採全域 revision。 |
| D Change journal/feed | append-only 記錄、可保存刪除及實體類型；cursor 是 journal position。 | direct publisher 及客戶端 writer 均須原子或可修復地記 journal。 | journal/索引讀寫及保留期限增加；冪等與重播需設計。 | 候選；需外部 publisher 導入及 reconciliation。 |
| E Snapshot listener | 子集合監聽可快送更新；移除事件需 tombstone/本地狀態辨別。 | REST-only runtime 不具通用 SDK listener；四平台 adapter 和 lifecycle 要求高。 | 長連線、重連及 read billing；離線長斷可能重新取回 query 結果。 | 不作主協定。 |
| F Notification + incremental pull | 通知只提示失效，客戶端仍按 delta/tombstone pull；poll 作漏訊修復。 | 通知需支援 REST/平台；所有 writer 必須發出或定期掃描補漏。 | 多一通知管道，但可維持 local-first/REST；需要 cursor journal。 | 需基準與 writer 原子性證據再決定。 |

## 待完成證據

- 對 100–10,000 合成教材分別量 Fake、Firestore Emulator、SQLite 的讀寫/HTTP/Storage/bytes/duration；明確說明 Emulator 不代表正式計費。
- 對照 CodePilot 發布程式的每種 Firestore/Storage path；驗證字幕與 Learning current 的獨立改動是否可見。
- 查明 Firestore REST `runQuery` filter/order/cursor 請求、索引限制與 deletion semantics，另做 Emulator 測試。
- 取得 Feature flag、backfill、舊版 Rules/Client 相容計畫後，才把候選方案提升為 accepted ADR。

## 官方文件依據

- Firestore query cursors 支援按排序欄位與唯一 tie-breaker 分頁；不同更新同一排序值時應加入唯一欄位：<https://firebase.google.com/docs/firestore/query-data/query-cursors>。
- Firestore REST StructuredQuery 定義 where/orderBy/startAt 等查詢欄位：<https://firebase.google.com/docs/firestore/reference/rest/v1/StructuredQuery>。
- Firestore trigger event 至少一次且不保證順序，journal consumer 必須冪等並允許重排：<https://firebase.google.com/docs/functions/firestore-events>。
- Firestore listener 的變更文件會計 read，斷線重連可能重新計費查詢結果：<https://firebase.google.com/docs/firestore/pricing>。
- 官方聚合指引列出 client transaction 離線限制、同文件寫入頻率和競爭重試風險：<https://firebase.google.com/docs/firestore/solutions/aggregation>。

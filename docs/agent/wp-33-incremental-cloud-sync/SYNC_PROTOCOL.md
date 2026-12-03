# WP-33 — Sync Protocol (草案)

狀態：待 WP-33.1 ADR 選定 protocol。以下是不可破壞的約束，不代表已採用 revision/journal schema。

## 身分與隔離

任何持久同步位置須以 Firebase project、登入/本機 account owner UID、Cloud Owner UID、entity/collection 類型及 protocol version 組合成不可混淆的 scope key。Reader profile 的本機資料仍隔離；cloudUid 只用於授權讀取路徑。

## 傳輸與套用約束

1. 初次或明確 recovery/reconciliation 可完整列舉並寫入本機。
2. Delta 必須包含所有被支援 entity 類型；material、Library Changes、subtitle manifest、mutable Learning current、standalone subtitle 及 progress 變更不可互相推定。
3. 分頁以穩定排序＋唯一 tie-breaker；每頁處理冪等。
4. 先把變更套用至 SQLite transaction，再以相同 scope 更新 cursor/checkpoint。崩潰重放可重複套用；cursor 不可先於資料。
5. 遠端刪除需要明確 tombstone/觀察狀態；保留本機進度、收藏及歷史，除非各自契約明確授權刪除。
6. Cursor 過期、格式升級或不連續時回到 scoped full reconciliation，不猜測跳過位置。
7. 同步/下載再次檢查身份與 consent；播放位置由本機 playback session 管理，遠端進度只產生 canonical/candidate，不即時 seek。

## Learning Content

保留 WP-32.3.1 的固定 Firestore `learningDocuments/current` 與 Storage `learning/{materialId}/current`。SHA-256 相同可命中本機 bytes，但仍驗證 manifest 和當前字幕 anchors。同步故障不得把未驗證內容設為 current。
